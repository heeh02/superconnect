use serde::{Deserialize, Serialize};
use zeroize::Zeroize;

const CONTRACT: &str = "SC-EMAIL-ACTIVATION-v1";
const MAX_REQUEST_BYTES: usize = 1_024;
const MAX_EMAIL_BYTES: usize = 254;
const MAX_REQUEST_ID_BYTES: usize = 64;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum EmailActivationWireError {
    Input,
    Serialization,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct EmailCodeRequest {
    email: String,
}

impl EmailCodeRequest {
    pub fn decode(bytes: &[u8]) -> Result<Self, EmailActivationWireError> {
        if bytes.is_empty() || bytes.len() > MAX_REQUEST_BYTES {
            return Err(EmailActivationWireError::Input);
        }
        let value: Self =
            serde_json::from_slice(bytes).map_err(|_| EmailActivationWireError::Input)?;
        validate_email(&value.email).map_err(|_| EmailActivationWireError::Input)?;
        Ok(value)
    }

    pub(super) fn take_normalized_email(&mut self) -> Result<String, ()> {
        let value = normalize_email(&self.email)?;
        self.email.zeroize();
        Ok(value)
    }
}

impl Drop for EmailCodeRequest {
    fn drop(&mut self) {
        self.email.zeroize();
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct EmailSessionRequest {
    request_id: String,
    code: String,
}

impl EmailSessionRequest {
    pub fn decode(bytes: &[u8]) -> Result<Self, EmailActivationWireError> {
        if bytes.is_empty() || bytes.len() > MAX_REQUEST_BYTES {
            return Err(EmailActivationWireError::Input);
        }
        let value: Self =
            serde_json::from_slice(bytes).map_err(|_| EmailActivationWireError::Input)?;
        if !valid_request_id(&value.request_id)
            || value.code.len() != 6
            || !value.code.bytes().all(|byte| byte.is_ascii_digit())
        {
            return Err(EmailActivationWireError::Input);
        }
        Ok(value)
    }

    pub(super) fn into_parts(mut self) -> (String, String) {
        let request_id = std::mem::take(&mut self.request_id);
        let code = std::mem::take(&mut self.code);
        (request_id, code)
    }
}

impl Drop for EmailSessionRequest {
    fn drop(&mut self) {
        self.code.zeroize();
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EmailCodeResponse {
    contract: &'static str,
    request_id: String,
    expires_at_unix_seconds: u64,
    resend_after_unix_seconds: u64,
}

impl EmailCodeResponse {
    pub(super) fn new(request_id: String, issued_at: u64) -> Result<Self, ()> {
        if !valid_request_id(&request_id) {
            return Err(());
        }
        Ok(Self {
            contract: CONTRACT,
            request_id,
            expires_at_unix_seconds: issued_at.checked_add(600).ok_or(())?,
            resend_after_unix_seconds: issued_at.checked_add(60).ok_or(())?,
        })
    }

    pub fn request_id(&self) -> &str {
        &self.request_id
    }

    pub fn expires_at_unix_seconds(&self) -> u64 {
        self.expires_at_unix_seconds
    }

    pub fn resend_after_unix_seconds(&self) -> u64 {
        self.resend_after_unix_seconds
    }

    pub fn encode_json(&self) -> Result<Vec<u8>, EmailActivationWireError> {
        serde_json::to_vec(self).map_err(|_| EmailActivationWireError::Serialization)
    }
}

pub(super) fn valid_request_id(value: &str) -> bool {
    value.starts_with("em_")
        && value.len() <= MAX_REQUEST_ID_BYTES
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-'))
}

pub(crate) fn normalize_email(value: &str) -> Result<String, ()> {
    validate_email(value)?;
    Ok(value.to_ascii_lowercase())
}

fn validate_email(value: &str) -> Result<(), ()> {
    if value.is_empty()
        || value.len() > MAX_EMAIL_BYTES
        || !value.is_ascii()
        || value.bytes().any(|byte| byte.is_ascii_whitespace())
    {
        return Err(());
    }
    let mut parts = value.split('@');
    let local = parts.next().ok_or(())?;
    let domain = parts.next().ok_or(())?;
    if parts.next().is_some()
        || local.is_empty()
        || local.len() > 64
        || domain.is_empty()
        || local.starts_with('.')
        || local.ends_with('.')
        || local.contains("..")
        || !local.bytes().all(valid_local_byte)
    {
        return Err(());
    }
    let labels = domain.split('.').collect::<Vec<_>>();
    if labels.len() < 2
        || labels.iter().any(|label| {
            label.is_empty()
                || label.len() > 63
                || label.starts_with('-')
                || label.ends_with('-')
                || !label
                    .bytes()
                    .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')
        })
    {
        return Err(());
    }
    Ok(())
}

fn valid_local_byte(byte: u8) -> bool {
    byte.is_ascii_alphanumeric()
        || matches!(
            byte,
            b'.' | b'!'
                | b'#'
                | b'$'
                | b'%'
                | b'&'
                | b'\''
                | b'*'
                | b'+'
                | b'-'
                | b'/'
                | b'='
                | b'?'
                | b'^'
                | b'_'
                | b'`'
                | b'{'
                | b'|'
                | b'}'
                | b'~'
        )
}
