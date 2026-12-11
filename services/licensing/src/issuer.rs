use crate::domain::{AccountSubject, ApplyError, DeviceThumbprint, LicenseLedger};
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use p256::ecdsa::signature::Signer as _;
use p256::ecdsa::{Signature, SigningKey};
use serde::Serialize;
use zeroize::Zeroizing;

const ONLINE_LIFETIME_SECONDS: u64 = 72 * 60 * 60;
const OFFLINE_GRACE_SECONDS: u64 = 14 * 24 * 60 * 60;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum IssueError {
    Configuration,
    Domain(ApplyError),
    TimeOverflow,
    Serialization,
}

pub struct LicenseIssuer {
    issuer: String,
    key_id: String,
    signing_key: SigningKey,
}

#[derive(Serialize)]
struct Header<'a> {
    alg: &'static str,
    typ: &'static str,
    kid: &'a str,
}

#[derive(Serialize)]
struct Claims<'a> {
    iss: &'a str,
    sub: &'a str,
    aud: &'a str,
    cnf: String,
    grant: &'static str,
    iat: u64,
    exp: u64,
    grace_until: u64,
    ver: u64,
    jti: &'a str,
}

impl LicenseIssuer {
    pub fn from_private_scalar(
        issuer: impl Into<String>,
        key_id: impl Into<String>,
        private_scalar: [u8; 32],
    ) -> Result<Self, IssueError> {
        let issuer = issuer.into();
        let key_id = key_id.into();
        if !valid_identifier(&issuer, 256) || !valid_identifier(&key_id, 128) {
            return Err(IssueError::Configuration);
        }
        let private_scalar = Zeroizing::new(private_scalar);
        let signing_key = SigningKey::from_bytes((&*private_scalar).into())
            .map_err(|_| IssueError::Configuration)?;
        Ok(Self {
            issuer,
            key_id,
            signing_key,
        })
    }

    pub fn public_key_sec1(&self) -> Vec<u8> {
        self.signing_key
            .verifying_key()
            .to_encoded_point(false)
            .as_bytes()
            .to_vec()
    }

    pub fn issue(
        &self,
        ledger: &LicenseLedger,
        account: &AccountSubject,
        device: DeviceThumbprint,
        issued_at_unix_seconds: u64,
        token_id: &str,
    ) -> Result<String, IssueError> {
        if issued_at_unix_seconds == 0 || !valid_identifier(token_id, 128) {
            return Err(IssueError::Configuration);
        }
        let (grant, version, audience) = ledger
            .grant_for_device(account, device)
            .map_err(IssueError::Domain)?;
        let expires_at = issued_at_unix_seconds
            .checked_add(ONLINE_LIFETIME_SECONDS)
            .ok_or(IssueError::TimeOverflow)?;
        let grace_until = expires_at
            .checked_add(OFFLINE_GRACE_SECONDS)
            .ok_or(IssueError::TimeOverflow)?;
        let header = serde_json::to_vec(&Header {
            alg: "ES256",
            typ: "SC-LICENSE-v1",
            kid: &self.key_id,
        })
        .map_err(|_| IssueError::Serialization)?;
        let claims = serde_json::to_vec(&Claims {
            iss: &self.issuer,
            sub: account.as_str(),
            aud: audience,
            cnf: URL_SAFE_NO_PAD.encode(device.0),
            grant: grant.claim(),
            iat: issued_at_unix_seconds,
            exp: expires_at,
            grace_until,
            ver: version,
            jti: token_id,
        })
        .map_err(|_| IssueError::Serialization)?;
        let protected = URL_SAFE_NO_PAD.encode(header);
        let payload = URL_SAFE_NO_PAD.encode(claims);
        let signing_input = format!("{protected}.{payload}");
        let signature: Signature = self.signing_key.sign(signing_input.as_bytes());
        Ok(format!(
            "{signing_input}.{}",
            URL_SAFE_NO_PAD.encode(signature.to_bytes())
        ))
    }
}

fn valid_identifier(value: &str, maximum: usize) -> bool {
    !value.is_empty()
        && value.len() <= maximum
        && value.chars().all(|character| !character.is_control())
}
