use base64::Engine as _;
use hmac::{Hmac, Mac};
use sha2::Sha256;
use zeroize::{Zeroize, Zeroizing};

use super::wire::normalize_email;
use crate::domain::AccountSubject;

const SUBJECT_DOMAIN: &[u8] = b"SC-EMAIL-SUBJECT-v1";

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum EmailActivationKeyError {
    Invalid,
}

pub struct EmailActivationKey {
    bytes: [u8; 32],
}

impl EmailActivationKey {
    pub fn new(bytes: [u8; 32]) -> Result<Self, EmailActivationKeyError> {
        if bytes.iter().all(|value| *value == 0) {
            return Err(EmailActivationKeyError::Invalid);
        }
        Ok(Self { bytes })
    }

    pub(super) fn mac(
        &self,
        domain: &[u8],
        parts: &[&[u8]],
    ) -> Result<Hmac<Sha256>, EmailActivationKeyError> {
        let mut mac = Hmac::<Sha256>::new_from_slice(&self.bytes)
            .map_err(|_| EmailActivationKeyError::Invalid)?;
        mac.update(domain);
        for part in parts {
            mac.update(&(part.len() as u64).to_be_bytes());
            mac.update(part);
        }
        Ok(mac)
    }

    /// Derive the opaque account subject used by email activation. Provider adapters may use this
    /// only to compare a server-returned customer address with the authenticated account binding;
    /// the address itself never becomes a claim or ledger field.
    pub fn account_subject_for_email(
        &self,
        email: &str,
    ) -> Result<AccountSubject, EmailActivationKeyError> {
        let normalized =
            Zeroizing::new(normalize_email(email).map_err(|_| EmailActivationKeyError::Invalid)?);
        let mac = self.mac(SUBJECT_DOMAIN, &[normalized.as_bytes()])?;
        AccountSubject::parse(format!(
            "email_{}",
            base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(mac.finalize().into_bytes())
        ))
        .map_err(|_| EmailActivationKeyError::Invalid)
    }
}

impl Drop for EmailActivationKey {
    fn drop(&mut self) {
        self.bytes.zeroize();
    }
}
