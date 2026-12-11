//! Cached Huawei Account Kit ID-token authentication for the license-service middleware.

use super::{AccountAuthenticationError, AccountSessionAuthenticator};
use crate::{AccountSubject, AuthenticatedAccount, UnixClock};
use axum::http::{header, HeaderMap};
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use rsa::pkcs1v15::{Signature, VerifyingKey};
use rsa::signature::Verifier as _;
use rsa::{BigUint, RsaPublicKey};
use serde::de::IgnoredAny;
use serde::Deserialize;
use sha2::Sha256;
use std::collections::BTreeMap;
use std::sync::{Arc, RwLock};
use zeroize::{Zeroize, Zeroizing};

const HUAWEI_ACCOUNT_ISSUER: &str = "https://accounts.huawei.com";
const MAX_JWKS_BYTES: usize = 64 * 1024;
const MAX_JWKS_KEYS: usize = 8;
const MAX_JWK_ID_BYTES: usize = 128;
const MIN_RSA_MODULUS_BYTES: usize = 256;
const MAX_RSA_MODULUS_BYTES: usize = 512;
const MAX_ID_TOKEN_BYTES: usize = 16 * 1024;
const MAX_HEADER_BYTES: usize = 1024;
const MAX_SIGNATURE_BYTES: usize = 512;
const MAX_KEYSET_AGE_SECONDS: u64 = 2 * 24 * 60 * 60;
const MAX_TOKEN_LIFETIME_SECONDS: u64 = 2 * 60 * 60;
const MAX_ISSUED_AT_SKEW_SECONDS: u64 = 5 * 60;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum HuaweiAccountConfigurationError {
    Input,
    KeySet,
    ClockRegression,
}

#[derive(Clone)]
pub struct HuaweiAccountJwks {
    inner: Arc<RwLock<HuaweiAccountKeySet>>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct HuaweiAccountClientId(String);

impl HuaweiAccountClientId {
    pub fn parse(value: String) -> Result<Self, HuaweiAccountConfigurationError> {
        valid_identifier(&value, 256)
            .then_some(Self(value))
            .ok_or(HuaweiAccountConfigurationError::Input)
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl HuaweiAccountJwks {
    pub fn from_json(
        bytes: &[u8],
        fetched_at_unix_seconds: u64,
    ) -> Result<Self, HuaweiAccountConfigurationError> {
        Ok(Self {
            inner: Arc::new(RwLock::new(parse_key_set(bytes, fetched_at_unix_seconds)?)),
        })
    }

    pub fn replace_json(
        &self,
        bytes: &[u8],
        fetched_at_unix_seconds: u64,
    ) -> Result<(), HuaweiAccountConfigurationError> {
        let replacement = parse_key_set(bytes, fetched_at_unix_seconds)?;
        let mut current = self
            .inner
            .write()
            .map_err(|_| HuaweiAccountConfigurationError::KeySet)?;
        if replacement.fetched_at_unix_seconds <= current.fetched_at_unix_seconds {
            return Err(HuaweiAccountConfigurationError::ClockRegression);
        }
        *current = replacement;
        Ok(())
    }

    fn key(
        &self,
        key_id: &str,
        now_unix_seconds: u64,
    ) -> Result<RsaPublicKey, AccountAuthenticationError> {
        let current = self
            .inner
            .read()
            .map_err(|_| AccountAuthenticationError::Unavailable)?;
        let age = now_unix_seconds
            .checked_sub(current.fetched_at_unix_seconds)
            .ok_or(AccountAuthenticationError::Unavailable)?;
        if age > MAX_KEYSET_AGE_SECONDS {
            return Err(AccountAuthenticationError::Unavailable);
        }
        current
            .keys
            .get(key_id)
            .cloned()
            .ok_or(AccountAuthenticationError::Rejected)
    }
}

struct HuaweiAccountKeySet {
    fetched_at_unix_seconds: u64,
    keys: BTreeMap<String, RsaPublicKey>,
}

#[derive(Clone)]
pub struct HuaweiAccountIdTokenAuthenticator<C> {
    client_id: HuaweiAccountClientId,
    keys: HuaweiAccountJwks,
    clock: C,
}

impl<C: UnixClock> HuaweiAccountIdTokenAuthenticator<C> {
    pub fn new(
        client_id: String,
        keys: HuaweiAccountJwks,
        clock: C,
    ) -> Result<Self, HuaweiAccountConfigurationError> {
        Self::from_client_id(HuaweiAccountClientId::parse(client_id)?, keys, clock)
    }

    pub fn from_client_id(
        client_id: HuaweiAccountClientId,
        keys: HuaweiAccountJwks,
        clock: C,
    ) -> Result<Self, HuaweiAccountConfigurationError> {
        Ok(Self {
            client_id,
            keys,
            clock,
        })
    }

    fn verify(&self, token: &str) -> Result<AuthenticatedAccount, AccountAuthenticationError> {
        if token.is_empty()
            || token.len() > MAX_ID_TOKEN_BYTES
            || token.bytes().any(|value| !value.is_ascii_graphic())
        {
            return Err(AccountAuthenticationError::Rejected);
        }
        let mut segments = token.split('.');
        let header_segment = segments
            .next()
            .ok_or(AccountAuthenticationError::Rejected)?;
        let payload_segment = segments
            .next()
            .ok_or(AccountAuthenticationError::Rejected)?;
        let signature_segment = segments
            .next()
            .ok_or(AccountAuthenticationError::Rejected)?;
        if segments.next().is_some() {
            return Err(AccountAuthenticationError::Rejected);
        }
        let header_bytes = Zeroizing::new(decode_segment(header_segment, MAX_HEADER_BYTES)?);
        let payload_bytes = Zeroizing::new(decode_segment(payload_segment, MAX_ID_TOKEN_BYTES)?);
        let signature_bytes = decode_segment(signature_segment, MAX_SIGNATURE_BYTES)?;
        let mut token_header: HuaweiIdTokenHeader = serde_json::from_slice(&header_bytes)
            .map_err(|_| AccountAuthenticationError::Rejected)?;
        if token_header.algorithm != "RS256"
            || token_header.token_type != "JWT"
            || !valid_identifier(&token_header.key_id, MAX_JWK_ID_BYTES)
        {
            return Err(AccountAuthenticationError::Rejected);
        }
        let now = self
            .clock
            .now_unix_seconds()
            .map_err(|_| AccountAuthenticationError::Unavailable)?;
        if now == 0 {
            return Err(AccountAuthenticationError::Unavailable);
        }
        let key = self.keys.key(&token_header.key_id, now)?;
        let signature = Signature::try_from(signature_bytes.as_slice())
            .map_err(|_| AccountAuthenticationError::Rejected)?;
        let signing_input = Zeroizing::new(format!("{header_segment}.{payload_segment}"));
        VerifyingKey::<Sha256>::new(key)
            .verify(signing_input.as_bytes(), &signature)
            .map_err(|_| AccountAuthenticationError::Rejected)?;

        let mut claims: HuaweiIdTokenClaims = serde_json::from_slice(&payload_bytes)
            .map_err(|_| AccountAuthenticationError::Rejected)?;
        let lifetime = claims
            .expires_at_unix_seconds
            .checked_sub(claims.issued_at_unix_seconds)
            .ok_or(AccountAuthenticationError::Rejected)?;
        if claims.issuer != HUAWEI_ACCOUNT_ISSUER
            || claims.audience != self.client_id.as_str()
            || claims
                .authorized_party
                .as_ref()
                .is_some_and(|value| value != self.client_id.as_str())
            || claims.expires_at_unix_seconds <= now
            || lifetime == 0
            || lifetime > MAX_TOKEN_LIFETIME_SECONDS
            || claims.issued_at_unix_seconds
                > now
                    .checked_add(MAX_ISSUED_AT_SKEW_SECONDS)
                    .ok_or(AccountAuthenticationError::Unavailable)?
        {
            return Err(AccountAuthenticationError::Rejected);
        }
        let subject = AccountSubject::parse(std::mem::take(&mut claims.subject))
            .map_err(|_| AccountAuthenticationError::Rejected)?;
        let issued_at_unix_seconds = claims.issued_at_unix_seconds;
        token_header.zeroize();
        Ok(AuthenticatedAccount::from_verified_subject(
            subject,
            issued_at_unix_seconds,
        ))
    }
}

impl<C: UnixClock> AccountSessionAuthenticator for HuaweiAccountIdTokenAuthenticator<C> {
    fn authenticate(
        &self,
        headers: &HeaderMap,
    ) -> Result<AuthenticatedAccount, AccountAuthenticationError> {
        let values = headers.get_all(header::AUTHORIZATION);
        let count = values.iter().count();
        if count == 0 {
            return Err(AccountAuthenticationError::Missing);
        }
        if count != 1 {
            return Err(AccountAuthenticationError::Rejected);
        }
        let value = values
            .iter()
            .next()
            .and_then(|value| value.to_str().ok())
            .ok_or(AccountAuthenticationError::Rejected)?;
        let token = value
            .strip_prefix("Bearer ")
            .ok_or(AccountAuthenticationError::Rejected)?;
        self.verify(token)
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct HuaweiJwksDocument {
    keys: Vec<HuaweiJwk>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct HuaweiJwk {
    kty: String,
    #[serde(rename = "use")]
    intended_use: String,
    alg: String,
    kid: String,
    n: String,
    e: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct HuaweiIdTokenHeader {
    #[serde(rename = "alg")]
    algorithm: String,
    #[serde(rename = "typ")]
    token_type: String,
    #[serde(rename = "kid")]
    key_id: String,
}

impl Zeroize for HuaweiIdTokenHeader {
    fn zeroize(&mut self) {
        self.algorithm.zeroize();
        self.token_type.zeroize();
        self.key_id.zeroize();
    }
}

#[derive(Deserialize)]
struct HuaweiIdTokenClaims {
    #[serde(rename = "iss")]
    issuer: String,
    #[serde(rename = "aud")]
    audience: String,
    #[serde(rename = "azp", default)]
    authorized_party: Option<String>,
    #[serde(rename = "sub")]
    subject: String,
    #[serde(rename = "iat")]
    issued_at_unix_seconds: u64,
    #[serde(rename = "exp")]
    expires_at_unix_seconds: u64,
    #[serde(flatten)]
    _ignored: BTreeMap<String, IgnoredAny>,
}

impl Drop for HuaweiIdTokenClaims {
    fn drop(&mut self) {
        self.issuer.zeroize();
        self.audience.zeroize();
        if let Some(value) = self.authorized_party.as_mut() {
            value.zeroize();
        }
        self.subject.zeroize();
    }
}

fn parse_key_set(
    bytes: &[u8],
    fetched_at_unix_seconds: u64,
) -> Result<HuaweiAccountKeySet, HuaweiAccountConfigurationError> {
    if bytes.is_empty() || bytes.len() > MAX_JWKS_BYTES || fetched_at_unix_seconds == 0 {
        return Err(HuaweiAccountConfigurationError::Input);
    }
    let document: HuaweiJwksDocument =
        serde_json::from_slice(bytes).map_err(|_| HuaweiAccountConfigurationError::KeySet)?;
    if document.keys.is_empty() || document.keys.len() > MAX_JWKS_KEYS {
        return Err(HuaweiAccountConfigurationError::KeySet);
    }
    let mut keys = BTreeMap::new();
    for key in document.keys {
        if key.kty != "RSA"
            || key.intended_use != "sig"
            || key.alg != "RS256"
            || !valid_identifier(&key.kid, MAX_JWK_ID_BYTES)
        {
            return Err(HuaweiAccountConfigurationError::KeySet);
        }
        let modulus = decode_segment(&key.n, MAX_RSA_MODULUS_BYTES)
            .map_err(|_| HuaweiAccountConfigurationError::KeySet)?;
        let exponent =
            decode_segment(&key.e, 8).map_err(|_| HuaweiAccountConfigurationError::KeySet)?;
        if !(MIN_RSA_MODULUS_BYTES..=MAX_RSA_MODULUS_BYTES).contains(&modulus.len()) {
            return Err(HuaweiAccountConfigurationError::KeySet);
        }
        let exponent = BigUint::from_bytes_be(&exponent);
        if exponent != BigUint::from(65_537_u32) {
            return Err(HuaweiAccountConfigurationError::KeySet);
        }
        let public_key = RsaPublicKey::new(BigUint::from_bytes_be(&modulus), exponent)
            .map_err(|_| HuaweiAccountConfigurationError::KeySet)?;
        if keys.insert(key.kid, public_key).is_some() {
            return Err(HuaweiAccountConfigurationError::KeySet);
        }
    }
    Ok(HuaweiAccountKeySet {
        fetched_at_unix_seconds,
        keys,
    })
}

fn decode_segment(value: &str, maximum: usize) -> Result<Vec<u8>, AccountAuthenticationError> {
    if value.is_empty() || value.len() > maximum.saturating_mul(2) || value.contains('=') {
        return Err(AccountAuthenticationError::Rejected);
    }
    let decoded = URL_SAFE_NO_PAD
        .decode(value)
        .map_err(|_| AccountAuthenticationError::Rejected)?;
    if decoded.is_empty() || decoded.len() > maximum || URL_SAFE_NO_PAD.encode(&decoded) != value {
        return Err(AccountAuthenticationError::Rejected);
    }
    Ok(decoded)
}

fn valid_identifier(value: &str, maximum: usize) -> bool {
    !value.is_empty()
        && value.len() <= maximum
        && value
            .bytes()
            .all(|character| character.is_ascii_graphic() && !character.is_ascii_whitespace())
}
