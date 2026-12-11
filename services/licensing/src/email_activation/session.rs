use super::key::EmailActivationKey;
use super::wire::EmailActivationWireError;
use crate::api::AuthenticatedAccount;
use crate::domain::AccountSubject;
use crate::http_server::{AccountAuthenticationError, AccountSessionAuthenticator, UnixClock};
use axum::http::{header, HeaderMap};
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use hmac::Mac;
use serde::{Deserialize, Serialize};
use std::sync::Arc;
use zeroize::{Zeroize, Zeroizing};

const CONTRACT: &str = "SC-EMAIL-ACTIVATION-v1";
const TOKEN_PREFIX: &str = "emailv1";
const SESSION_DOMAIN: &[u8] = b"SC-EMAIL-SESSION-v1";
const MAX_TOKEN_BYTES: usize = 2_048;
const SESSION_LIFETIME_SECONDS: u64 = 900;

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct SessionPayload {
    contract: String,
    subject: String,
    issued_at_unix_seconds: u64,
    expires_at_unix_seconds: u64,
    nonce_base64_url: String,
}

impl Drop for SessionPayload {
    fn drop(&mut self) {
        self.subject.zeroize();
        self.nonce_base64_url.zeroize();
    }
}

pub struct EmailSessionResponse {
    session_token: String,
    expires_at_unix_seconds: u64,
}

impl EmailSessionResponse {
    pub(super) fn issue(
        key: &EmailActivationKey,
        subject: &AccountSubject,
        now: u64,
        nonce: &[u8; 16],
    ) -> Result<Self, ()> {
        let expires = now.checked_add(SESSION_LIFETIME_SECONDS).ok_or(())?;
        let payload = serde_json::to_vec(&SessionPayload {
            contract: CONTRACT.to_owned(),
            subject: subject.as_str().to_owned(),
            issued_at_unix_seconds: now,
            expires_at_unix_seconds: expires,
            nonce_base64_url: URL_SAFE_NO_PAD.encode(nonce),
        })
        .map_err(|_| ())?;
        let encoded = URL_SAFE_NO_PAD.encode(&payload);
        let mac = key
            .mac(SESSION_DOMAIN, &[encoded.as_bytes()])
            .map_err(|_| ())?;
        let signature = URL_SAFE_NO_PAD.encode(mac.finalize().into_bytes());
        Ok(Self {
            session_token: format!("{TOKEN_PREFIX}.{encoded}.{signature}"),
            expires_at_unix_seconds: expires,
        })
    }

    pub fn session_token(&self) -> &str {
        &self.session_token
    }

    pub fn expires_at_unix_seconds(&self) -> u64 {
        self.expires_at_unix_seconds
    }

    pub fn encode_json(&self) -> Result<Vec<u8>, EmailActivationWireError> {
        #[derive(Serialize)]
        #[serde(rename_all = "camelCase")]
        struct Response<'a> {
            contract: &'static str,
            session_token: &'a str,
            expires_at_unix_seconds: u64,
        }
        serde_json::to_vec(&Response {
            contract: CONTRACT,
            session_token: &self.session_token,
            expires_at_unix_seconds: self.expires_at_unix_seconds,
        })
        .map_err(|_| EmailActivationWireError::Serialization)
    }
}

impl Drop for EmailSessionResponse {
    fn drop(&mut self) {
        self.session_token.zeroize();
    }
}

pub struct EmailSessionAuthenticator<C> {
    key: Arc<EmailActivationKey>,
    clock: C,
}

impl<C> EmailSessionAuthenticator<C> {
    pub fn new(key: Arc<EmailActivationKey>, clock: C) -> Self {
        Self { key, clock }
    }
}

impl<C: UnixClock> AccountSessionAuthenticator for EmailSessionAuthenticator<C> {
    fn authenticate(
        &self,
        headers: &HeaderMap,
    ) -> Result<AuthenticatedAccount, AccountAuthenticationError> {
        let mut values = headers.get_all(header::AUTHORIZATION).iter();
        let value = values.next().ok_or(AccountAuthenticationError::Missing)?;
        if values.next().is_some() {
            return Err(AccountAuthenticationError::Rejected);
        }
        let raw = value
            .to_str()
            .map_err(|_| AccountAuthenticationError::Rejected)?;
        let token = raw
            .strip_prefix("Bearer ")
            .filter(|value| !value.is_empty() && !value.contains(' '))
            .ok_or(AccountAuthenticationError::Rejected)?;
        let now = self
            .clock
            .now_unix_seconds()
            .map_err(|_| AccountAuthenticationError::Unavailable)?;
        verify_token(&self.key, token, now).map_err(|_| AccountAuthenticationError::Rejected)
    }
}

fn verify_token(
    key: &EmailActivationKey,
    token: &str,
    now: u64,
) -> Result<AuthenticatedAccount, ()> {
    if token.len() > MAX_TOKEN_BYTES {
        return Err(());
    }
    let mut parts = token.split('.');
    if parts.next() != Some(TOKEN_PREFIX) {
        return Err(());
    }
    let encoded = parts.next().ok_or(())?;
    let signature = parts.next().ok_or(())?;
    if parts.next().is_some() {
        return Err(());
    }
    let payload_bytes = Zeroizing::new(decode_canonical(encoded, 1_024)?);
    let signature_bytes = Zeroizing::new(decode_canonical(signature, 32)?);
    if signature_bytes.len() != 32 {
        return Err(());
    }
    key.mac(SESSION_DOMAIN, &[encoded.as_bytes()])
        .map_err(|_| ())?
        .verify_slice(&signature_bytes)
        .map_err(|_| ())?;
    let payload: SessionPayload = serde_json::from_slice(&payload_bytes).map_err(|_| ())?;
    let nonce = decode_canonical(&payload.nonce_base64_url, 16)?;
    if payload.contract != CONTRACT
        || nonce.len() != 16
        || payload.issued_at_unix_seconds == 0
        || payload.expires_at_unix_seconds <= payload.issued_at_unix_seconds
        || payload
            .expires_at_unix_seconds
            .checked_sub(payload.issued_at_unix_seconds)
            != Some(SESSION_LIFETIME_SECONDS)
        || now < payload.issued_at_unix_seconds
        || now > payload.expires_at_unix_seconds
    {
        return Err(());
    }
    let subject = AccountSubject::parse(payload.subject.clone()).map_err(|_| ())?;
    Ok(AuthenticatedAccount::from_verified_subject(
        subject,
        payload.issued_at_unix_seconds,
    ))
}

fn decode_canonical(value: &str, maximum: usize) -> Result<Vec<u8>, ()> {
    if value.is_empty() || value.len() > maximum.saturating_mul(2) {
        return Err(());
    }
    let decoded = URL_SAFE_NO_PAD.decode(value).map_err(|_| ())?;
    if decoded.len() > maximum || URL_SAFE_NO_PAD.encode(&decoded) != value {
        return Err(());
    }
    Ok(decoded)
}
