//! Zeroizing active and historical HMAC audit-key ownership.

use super::StateStoreError;
use std::collections::BTreeSet;
use zeroize::{Zeroize, Zeroizing};

const MAX_HISTORICAL_KEYS: usize = 8;

pub struct LicenseAuditKey {
    id: String,
    bytes: [u8; 32],
}

impl LicenseAuditKey {
    pub fn new(id: String, bytes: [u8; 32]) -> Result<Self, StateStoreError> {
        if !valid_key_id(&id) || bytes.iter().all(|value| *value == 0) {
            return Err(StateStoreError::Input);
        }
        Ok(Self { id, bytes })
    }

    pub fn id(&self) -> &str {
        &self.id
    }

    pub(super) fn bytes(&self) -> &[u8; 32] {
        &self.bytes
    }
}

impl Drop for LicenseAuditKey {
    fn drop(&mut self) {
        self.bytes.zeroize();
    }
}

pub struct LicenseAuditKeyring {
    active: LicenseAuditKey,
    historical: Vec<LicenseAuditKey>,
}

impl LicenseAuditKeyring {
    pub fn new(
        active: LicenseAuditKey,
        historical: Vec<LicenseAuditKey>,
    ) -> Result<Self, StateStoreError> {
        if historical.len() > MAX_HISTORICAL_KEYS {
            return Err(StateStoreError::Input);
        }
        let mut ids = BTreeSet::new();
        if !ids.insert(active.id.as_str())
            || historical.iter().any(|key| !ids.insert(key.id.as_str()))
        {
            return Err(StateStoreError::Input);
        }
        Ok(Self { active, historical })
    }

    pub fn active_key_id(&self) -> &str {
        &self.active.id
    }

    pub(super) fn active(&self) -> &LicenseAuditKey {
        &self.active
    }

    pub(super) fn find(&self, id: &str) -> Option<&LicenseAuditKey> {
        std::iter::once(&self.active)
            .chain(self.historical.iter())
            .find(|key| key.id == id)
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum LicenseAuditSecretError {
    Unavailable,
    Rejected,
}

pub trait LicenseAuditSecretProvider: Send + Sync {
    fn load_audit_key(&self, key_id: &str) -> Result<Zeroizing<Vec<u8>>, LicenseAuditSecretError>;
}

pub fn load_license_audit_keyring(
    provider: &impl LicenseAuditSecretProvider,
    active_key_id: &str,
    historical_key_ids: &[String],
) -> Result<LicenseAuditKeyring, StateStoreError> {
    if historical_key_ids.len() > MAX_HISTORICAL_KEYS {
        return Err(StateStoreError::Input);
    }
    let active = load_key(provider, active_key_id)?;
    let historical = historical_key_ids
        .iter()
        .map(|id| load_key(provider, id))
        .collect::<Result<Vec<_>, _>>()?;
    LicenseAuditKeyring::new(active, historical)
}

fn load_key(
    provider: &impl LicenseAuditSecretProvider,
    id: &str,
) -> Result<LicenseAuditKey, StateStoreError> {
    let bytes = provider.load_audit_key(id).map_err(|error| match error {
        LicenseAuditSecretError::Unavailable => StateStoreError::Unavailable,
        LicenseAuditSecretError::Rejected => StateStoreError::Input,
    })?;
    let bytes: [u8; 32] = bytes
        .as_slice()
        .try_into()
        .map_err(|_| StateStoreError::Input)?;
    LicenseAuditKey::new(id.to_owned(), bytes)
}

fn valid_key_id(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 64
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-'))
}
