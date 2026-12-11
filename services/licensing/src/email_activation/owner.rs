use super::key::EmailActivationKey;
use super::session::EmailSessionResponse;
use super::store::{PendingCode, PendingCodeStore};
use super::wire::{EmailCodeRequest, EmailCodeResponse, EmailSessionRequest};
use crate::domain::AccountSubject;
use crate::entropy::{EntropyError, SecureEntropy};
use crate::StateStoreError;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use hmac::Mac;
use std::path::Path;
use std::sync::Arc;
use zeroize::{Zeroize, Zeroizing};

const CODE_DOMAIN: &[u8] = b"SC-EMAIL-CODE-v1";
const REQUEST_RANDOM_BYTES: usize = 16;
const CODE_MODULUS: u32 = 1_000_000;
const MAX_IDENTIFIER_ATTEMPTS: usize = 3;
pub(super) const MAX_CODE_ATTEMPTS: u8 = 5;
const MAX_PENDING_CODES: usize = 100_000;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum EmailActivationError {
    Input,
    Entropy,
    Clock,
    Rejected,
    Exhausted,
    Unavailable,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum EmailCodeDeliveryError {
    Unavailable,
    Rejected,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum EmailCodeDeliveryStatus {
    Sent,
    Throttled,
    Unavailable,
    Rejected,
}

pub trait EmailCodeDelivery {
    fn deliver_code(
        &mut self,
        email: &str,
        code: &str,
        expires_at_unix_seconds: u64,
    ) -> Result<(), EmailCodeDeliveryError>;
}

pub struct EmailCodeDispatch {
    response: EmailCodeResponse,
    delivery_status: EmailCodeDeliveryStatus,
}

impl EmailCodeDispatch {
    pub fn response(&self) -> &EmailCodeResponse {
        &self.response
    }

    pub fn delivery_status(&self) -> EmailCodeDeliveryStatus {
        self.delivery_status
    }
}

pub struct EmailActivationOwner<E, D> {
    key: Arc<EmailActivationKey>,
    entropy: E,
    delivery: D,
    pending: PendingCodeStore,
    last_now: u64,
}

impl<E: SecureEntropy, D: EmailCodeDelivery> EmailActivationOwner<E, D> {
    pub fn new(key: Arc<EmailActivationKey>, entropy: E, delivery: D) -> Self {
        Self {
            key,
            entropy,
            delivery,
            pending: PendingCodeStore::memory(),
            last_now: 0,
        }
    }

    pub fn new_durable(
        key: Arc<EmailActivationKey>,
        entropy: E,
        delivery: D,
        database_path: impl AsRef<Path>,
    ) -> Result<Self, StateStoreError> {
        Ok(Self {
            key,
            entropy,
            delivery,
            pending: PendingCodeStore::sqlite(database_path)?,
            last_now: 0,
        })
    }

    pub fn request_code(
        &mut self,
        mut request: EmailCodeRequest,
        now: u64,
    ) -> Result<EmailCodeDispatch, EmailActivationError> {
        self.observe_time(now)?;
        let email = Zeroizing::new(
            request
                .take_normalized_email()
                .map_err(|_| EmailActivationError::Input)?,
        );
        let subject = self.subject(&email)?;
        if let Some((active_id, active)) = self
            .pending
            .active_for_subject(&subject)
            .map_err(map_store_error)?
        {
            if now < active.issued_at.saturating_add(60) && now <= active.expires_at {
                let response = EmailCodeResponse::new(active_id, active.issued_at)
                    .map_err(|_| EmailActivationError::Clock)?;
                return Ok(EmailCodeDispatch {
                    response,
                    delivery_status: EmailCodeDeliveryStatus::Throttled,
                });
            }
            self.remove_pending(&active_id)?;
        }

        if self.pending.count().map_err(map_store_error)? >= MAX_PENDING_CODES {
            return Err(EmailActivationError::Exhausted);
        }

        let request_id = self.generate_request_id()?;
        let code = Zeroizing::new(self.generate_code()?);
        let response = EmailCodeResponse::new(request_id.clone(), now)
            .map_err(|_| EmailActivationError::Clock)?;
        let verifier = self.code_verifier(&request_id, &subject, &code)?;
        let pending = PendingCode {
            subject: subject.clone(),
            verifier,
            issued_at: now,
            expires_at: response.expires_at_unix_seconds(),
            failed_attempts: 0,
        };
        self.pending
            .insert(request_id.clone(), pending)
            .map_err(map_store_error)?;
        let delivery_status =
            match self
                .delivery
                .deliver_code(&email, &code, response.expires_at_unix_seconds())
            {
                Ok(()) => EmailCodeDeliveryStatus::Sent,
                Err(EmailCodeDeliveryError::Unavailable) => {
                    self.remove_pending(&request_id)?;
                    EmailCodeDeliveryStatus::Unavailable
                }
                Err(EmailCodeDeliveryError::Rejected) => {
                    self.remove_pending(&request_id)?;
                    EmailCodeDeliveryStatus::Rejected
                }
            };
        Ok(EmailCodeDispatch {
            response,
            delivery_status,
        })
    }

    pub fn verify_code(
        &mut self,
        request: EmailSessionRequest,
        now: u64,
    ) -> Result<EmailSessionResponse, EmailActivationError> {
        self.observe_time(now)?;
        let (request_id, code) = request.into_parts();
        let code = Zeroizing::new(code);
        let Some(pending) = self.pending.load(&request_id).map_err(map_store_error)? else {
            let _ = self
                .key
                .mac(
                    CODE_DOMAIN,
                    &[request_id.as_bytes(), b"email_missing", code.as_bytes()],
                )
                .and_then(|mac| {
                    mac.verify_slice(&[0_u8; 32])
                        .map_err(|_| super::key::EmailActivationKeyError::Invalid)
                });
            return Err(EmailActivationError::Rejected);
        };
        if now < pending.issued_at {
            return Err(EmailActivationError::Clock);
        }
        if now > pending.expires_at {
            self.remove_pending(&request_id)?;
            return Err(EmailActivationError::Rejected);
        }
        let mac = self
            .key
            .mac(
                CODE_DOMAIN,
                &[
                    request_id.as_bytes(),
                    pending.subject.as_str().as_bytes(),
                    code.as_bytes(),
                ],
            )
            .map_err(|_| EmailActivationError::Input)?;
        let valid = mac.verify_slice(&pending.verifier).is_ok();
        if !valid {
            self.pending
                .record_failed_attempt(&request_id)
                .map_err(map_store_error)?;
            return Err(EmailActivationError::Rejected);
        }
        let subject = pending.subject.clone();
        if !self.remove_pending(&request_id)? {
            return Err(EmailActivationError::Rejected);
        }
        let mut nonce = [0_u8; 16];
        self.entropy.fill(&mut nonce).map_err(map_entropy_error)?;
        if nonce.iter().all(|value| *value == 0) {
            nonce.zeroize();
            return Err(EmailActivationError::Entropy);
        }
        let result = EmailSessionResponse::issue(&self.key, &subject, now, &nonce)
            .map_err(|_| EmailActivationError::Clock);
        nonce.zeroize();
        result
    }

    fn observe_time(&mut self, now: u64) -> Result<(), EmailActivationError> {
        if now == 0 || now < self.last_now {
            return Err(EmailActivationError::Clock);
        }
        self.last_now = now;
        self.pending.purge_expired(now).map_err(map_store_error)
    }

    fn subject(&self, email: &str) -> Result<AccountSubject, EmailActivationError> {
        self.key
            .account_subject_for_email(email)
            .map_err(|_| EmailActivationError::Input)
    }

    fn code_verifier(
        &self,
        request_id: &str,
        subject: &AccountSubject,
        code: &str,
    ) -> Result<[u8; 32], EmailActivationError> {
        Ok(self
            .key
            .mac(
                CODE_DOMAIN,
                &[
                    request_id.as_bytes(),
                    subject.as_str().as_bytes(),
                    code.as_bytes(),
                ],
            )
            .map_err(|_| EmailActivationError::Input)?
            .finalize()
            .into_bytes()
            .into())
    }

    fn generate_request_id(&mut self) -> Result<String, EmailActivationError> {
        for _ in 0..MAX_IDENTIFIER_ATTEMPTS {
            let mut random = [0_u8; REQUEST_RANDOM_BYTES];
            self.entropy.fill(&mut random).map_err(map_entropy_error)?;
            if random.iter().all(|value| *value == 0) {
                random.zeroize();
                continue;
            }
            let id = format!("em_{}", URL_SAFE_NO_PAD.encode(random));
            random.zeroize();
            if !self.pending.contains(&id).map_err(map_store_error)? {
                return Ok(id);
            }
        }
        Err(EmailActivationError::Exhausted)
    }

    fn generate_code(&mut self) -> Result<String, EmailActivationError> {
        for _ in 0..MAX_IDENTIFIER_ATTEMPTS {
            let mut random = [0_u8; 4];
            self.entropy.fill(&mut random).map_err(map_entropy_error)?;
            let value = u32::from_be_bytes(random);
            random.zeroize();
            let limit = u32::MAX - (u32::MAX % CODE_MODULUS);
            if value < limit {
                return Ok(format!("{:06}", value % CODE_MODULUS));
            }
        }
        Err(EmailActivationError::Exhausted)
    }

    fn remove_pending(&mut self, request_id: &str) -> Result<bool, EmailActivationError> {
        self.pending.remove(request_id).map_err(map_store_error)
    }
}

fn map_entropy_error(_error: EntropyError) -> EmailActivationError {
    EmailActivationError::Entropy
}

fn map_store_error(_error: StateStoreError) -> EmailActivationError {
    EmailActivationError::Unavailable
}
