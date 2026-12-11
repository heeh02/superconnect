use crate::domain::{
    AccountSubject, ApplyError, DeviceEnrollment, DeviceThumbprint, LicenseLedger,
};
use crate::issuer::{IssueError, LicenseIssuer};
use p256::ecdsa::signature::Verifier as _;
use p256::ecdsa::{Signature, VerifyingKey};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};

const PROOF_DOMAIN: &[u8] = b"SC-DEVICE-PROOF-v1";
const MAX_CHALLENGE_ID_BYTES: usize = 128;
const MAX_AUDIENCE_BYTES: usize = 128;
const MAX_CHALLENGE_LIFETIME_SECONDS: u64 = 5 * 60;
const MAX_PENDING_CHALLENGES: usize = 4096;
const MAX_ALLOWED_AUDIENCES: usize = 16;
const PUBLIC_KEY_BYTES: usize = 65;
const MAX_DER_SIGNATURE_BYTES: usize = 80;

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub enum DeviceProofOperation {
    Enroll,
    Refresh,
}

impl DeviceProofOperation {
    fn code(self) -> u8 {
        match self {
            Self::Enroll => 1,
            Self::Refresh => 2,
        }
    }
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct DeviceProofChallenge {
    pub id: String,
    pub operation: DeviceProofOperation,
    pub audience: String,
    pub nonce: [u8; 32],
    pub expires_at_unix_seconds: u64,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BeginDeviceProofChallenge {
    pub account: AccountSubject,
    pub operation: DeviceProofOperation,
    pub audience: String,
    pub challenge_id: String,
    pub nonce: [u8; 32],
    pub now_unix_seconds: u64,
    pub expires_at_unix_seconds: u64,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct DeviceProofSubmission {
    pub challenge_id: String,
    pub public_key_sec1: Vec<u8>,
    pub signature_der: Vec<u8>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct DeviceGrantEnvelope {
    pub token: String,
    pub authenticated_server_time_unix_seconds: u64,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ProofError {
    Identifier,
    Audience,
    Time,
    Nonce,
    Capacity,
    DuplicateChallenge,
    ChallengeMissing,
    AccountMismatch,
    OperationMismatch,
    Expired,
    PublicKey,
    Signature,
    Domain(ApplyError),
    Issue(IssueError),
}

#[derive(Clone, Debug, Eq, PartialEq)]
struct PendingChallenge {
    account: AccountSubject,
    challenge: DeviceProofChallenge,
}

pub struct DeviceGrantExchange {
    allowed_audiences: BTreeSet<String>,
    pending: BTreeMap<String, PendingChallenge>,
}

#[derive(Deserialize, Serialize)]
pub(crate) struct DeviceGrantExchangeSnapshot {
    pending: Vec<PendingChallengeSnapshot>,
}

#[derive(Deserialize, Serialize)]
struct PendingChallengeSnapshot {
    account: AccountSubject,
    challenge: DeviceProofChallenge,
}

impl DeviceGrantExchange {
    pub fn delete_account(&mut self, account: &AccountSubject) -> bool {
        let before = self.pending.len();
        self.pending
            .retain(|_, pending| &pending.account != account);
        self.pending.len() != before
    }

    pub(crate) fn snapshot(&self) -> DeviceGrantExchangeSnapshot {
        DeviceGrantExchangeSnapshot {
            pending: self
                .pending
                .values()
                .map(|pending| PendingChallengeSnapshot {
                    account: pending.account.clone(),
                    challenge: pending.challenge.clone(),
                })
                .collect(),
        }
    }

    pub(crate) fn restore_pending(
        &mut self,
        snapshot: DeviceGrantExchangeSnapshot,
    ) -> Result<(), ()> {
        if snapshot.pending.len() > MAX_PENDING_CHALLENGES {
            return Err(());
        }
        let mut pending = BTreeMap::new();
        for value in snapshot.pending {
            let PendingChallengeSnapshot { account, challenge } = value;
            if !valid_identifier(account.as_str(), 256)
                || !valid_identifier(&challenge.id, MAX_CHALLENGE_ID_BYTES)
                || !valid_identifier(&challenge.audience, MAX_AUDIENCE_BYTES)
                || challenge.expires_at_unix_seconds == 0
                || challenge.nonce.iter().all(|byte| *byte == 0)
            {
                return Err(());
            }
            if !self.allowed_audiences.contains(&challenge.audience) {
                continue;
            }
            if pending
                .insert(
                    challenge.id.clone(),
                    PendingChallenge { account, challenge },
                )
                .is_some()
            {
                return Err(());
            }
        }
        self.pending = pending;
        Ok(())
    }

    pub fn new(allowed_audiences: impl IntoIterator<Item = String>) -> Result<Self, ProofError> {
        let allowed_audiences: BTreeSet<String> = allowed_audiences.into_iter().collect();
        if allowed_audiences.is_empty()
            || allowed_audiences.len() > MAX_ALLOWED_AUDIENCES
            || allowed_audiences
                .iter()
                .any(|value| !valid_identifier(value, MAX_AUDIENCE_BYTES))
        {
            return Err(ProofError::Audience);
        }
        Ok(Self {
            allowed_audiences,
            pending: BTreeMap::new(),
        })
    }

    pub fn begin(
        &mut self,
        request: BeginDeviceProofChallenge,
    ) -> Result<DeviceProofChallenge, ProofError> {
        let BeginDeviceProofChallenge {
            account,
            operation,
            audience,
            challenge_id,
            nonce,
            now_unix_seconds,
            expires_at_unix_seconds,
        } = request;
        if !valid_identifier(&audience, MAX_AUDIENCE_BYTES)
            || !valid_identifier(&challenge_id, MAX_CHALLENGE_ID_BYTES)
        {
            return Err(ProofError::Identifier);
        }
        if !self.allowed_audiences.contains(&audience) {
            return Err(ProofError::Audience);
        }
        if now_unix_seconds == 0
            || expires_at_unix_seconds <= now_unix_seconds
            || expires_at_unix_seconds - now_unix_seconds > MAX_CHALLENGE_LIFETIME_SECONDS
        {
            return Err(ProofError::Time);
        }
        if nonce.iter().all(|byte| *byte == 0) {
            return Err(ProofError::Nonce);
        }
        self.pending
            .retain(|_, value| value.challenge.expires_at_unix_seconds > now_unix_seconds);
        if self.pending.len() >= MAX_PENDING_CHALLENGES {
            return Err(ProofError::Capacity);
        }
        if self.pending.contains_key(&challenge_id) {
            return Err(ProofError::DuplicateChallenge);
        }
        let challenge = DeviceProofChallenge {
            id: challenge_id.clone(),
            operation,
            audience,
            nonce,
            expires_at_unix_seconds,
        };
        self.pending.insert(
            challenge_id,
            PendingChallenge {
                account,
                challenge: challenge.clone(),
            },
        );
        Ok(challenge)
    }

    pub fn enroll(
        &mut self,
        ledger: &mut LicenseLedger,
        account: &AccountSubject,
        submission: DeviceProofSubmission,
        now_unix_seconds: u64,
    ) -> Result<(DeviceThumbprint, bool), ProofError> {
        let verified = self.verify_and_consume(
            account,
            DeviceProofOperation::Enroll,
            submission,
            now_unix_seconds,
        )?;
        let changed = ledger
            .enroll_device(DeviceEnrollment {
                account: account.clone(),
                audience: verified.audience,
                thumbprint: verified.thumbprint,
                proof_receipt_sha256: verified.proof_receipt_sha256,
                enrolled_at_unix_seconds: now_unix_seconds,
            })
            .map_err(ProofError::Domain)?;
        Ok((verified.thumbprint, changed))
    }

    pub fn refresh(
        &mut self,
        ledger: &LicenseLedger,
        issuer: &LicenseIssuer,
        account: &AccountSubject,
        submission: DeviceProofSubmission,
        now_unix_seconds: u64,
        token_id: &str,
    ) -> Result<DeviceGrantEnvelope, ProofError> {
        let verified = self.verify_and_consume(
            account,
            DeviceProofOperation::Refresh,
            submission,
            now_unix_seconds,
        )?;
        let token = issuer
            .issue(
                ledger,
                account,
                verified.thumbprint,
                now_unix_seconds,
                token_id,
            )
            .map_err(ProofError::Issue)?;
        Ok(DeviceGrantEnvelope {
            token,
            authenticated_server_time_unix_seconds: now_unix_seconds,
        })
    }

    fn verify_and_consume(
        &mut self,
        account: &AccountSubject,
        operation: DeviceProofOperation,
        submission: DeviceProofSubmission,
        now_unix_seconds: u64,
    ) -> Result<VerifiedDeviceProof, ProofError> {
        if !valid_identifier(&submission.challenge_id, MAX_CHALLENGE_ID_BYTES) {
            return Err(ProofError::Identifier);
        }
        let pending = self
            .pending
            .get(&submission.challenge_id)
            .cloned()
            .ok_or(ProofError::ChallengeMissing)?;
        if &pending.account != account {
            return Err(ProofError::AccountMismatch);
        }
        if pending.challenge.operation != operation {
            return Err(ProofError::OperationMismatch);
        }

        // Once the authenticated account and operation match, every attempt consumes the nonce.
        // A bad signature must request a fresh challenge instead of receiving a reusable oracle.
        self.pending.remove(&submission.challenge_id);
        if now_unix_seconds == 0 || now_unix_seconds > pending.challenge.expires_at_unix_seconds {
            return Err(ProofError::Expired);
        }
        let message = device_proof_message(&pending.challenge, &submission.public_key_sec1)?;
        if submission.signature_der.is_empty()
            || submission.signature_der.len() > MAX_DER_SIGNATURE_BYTES
        {
            return Err(ProofError::Signature);
        }
        let verifying_key = VerifyingKey::from_sec1_bytes(&submission.public_key_sec1)
            .map_err(|_| ProofError::PublicKey)?;
        let signature =
            Signature::from_der(&submission.signature_der).map_err(|_| ProofError::Signature)?;
        verifying_key
            .verify(&message, &signature)
            .map_err(|_| ProofError::Signature)?;
        let thumbprint = DeviceThumbprint(Sha256::digest(&submission.public_key_sec1).into());
        let mut receipt = Sha256::new();
        receipt.update(&message);
        receipt.update((submission.signature_der.len() as u16).to_be_bytes());
        receipt.update(&submission.signature_der);
        Ok(VerifiedDeviceProof {
            audience: pending.challenge.audience,
            thumbprint,
            proof_receipt_sha256: receipt.finalize().into(),
        })
    }
}

struct VerifiedDeviceProof {
    audience: String,
    thumbprint: DeviceThumbprint,
    proof_receipt_sha256: [u8; 32],
}

pub fn device_proof_message(
    challenge: &DeviceProofChallenge,
    public_key_sec1: &[u8],
) -> Result<Vec<u8>, ProofError> {
    if !valid_identifier(&challenge.id, MAX_CHALLENGE_ID_BYTES)
        || !valid_identifier(&challenge.audience, MAX_AUDIENCE_BYTES)
    {
        return Err(ProofError::Identifier);
    }
    if challenge.expires_at_unix_seconds == 0 {
        return Err(ProofError::Time);
    }
    if challenge.nonce.iter().all(|byte| *byte == 0) {
        return Err(ProofError::Nonce);
    }
    if public_key_sec1.len() != PUBLIC_KEY_BYTES || public_key_sec1.first() != Some(&0x04) {
        return Err(ProofError::PublicKey);
    }
    let audience_length =
        u16::try_from(challenge.audience.len()).map_err(|_| ProofError::Identifier)?;
    let challenge_length = u16::try_from(challenge.id.len()).map_err(|_| ProofError::Identifier)?;
    let mut message = Vec::with_capacity(
        PROOF_DOMAIN.len()
            + 2
            + 2
            + challenge.audience.len()
            + 2
            + challenge.id.len()
            + 32
            + 8
            + PUBLIC_KEY_BYTES,
    );
    message.extend_from_slice(PROOF_DOMAIN);
    message.push(0);
    message.push(challenge.operation.code());
    message.extend_from_slice(&audience_length.to_be_bytes());
    message.extend_from_slice(challenge.audience.as_bytes());
    message.extend_from_slice(&challenge_length.to_be_bytes());
    message.extend_from_slice(challenge.id.as_bytes());
    message.extend_from_slice(&challenge.nonce);
    message.extend_from_slice(&challenge.expires_at_unix_seconds.to_be_bytes());
    message.extend_from_slice(public_key_sec1);
    Ok(message)
}

fn valid_identifier(value: &str, maximum: usize) -> bool {
    !value.is_empty()
        && value.len() <= maximum
        && value.chars().all(|character| !character.is_control())
}
