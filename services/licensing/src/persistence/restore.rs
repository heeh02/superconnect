//! Exact-revision restore into an empty SQLite state store.

use super::{
    audit, SqliteLicenseStateStore, StateStoreError, StoredLicenseState, MAX_STATE_BYTES,
    STATE_CONTRACT,
};
use rusqlite::{params, OptionalExtension, TransactionBehavior};
use sha2::{Digest, Sha256};

impl SqliteLicenseStateStore {
    pub fn restore_empty(&mut self, state: &StoredLicenseState) -> Result<(), StateStoreError> {
        if state.revision == 0 || state.state.is_empty() || state.state.len() > MAX_STATE_BYTES {
            return Err(StateStoreError::Input);
        }
        let revision = i64::try_from(state.revision).map_err(|_| StateStoreError::Input)?;
        let checksum: [u8; 32] = Sha256::digest(&state.state).into();
        let transaction = self
            .connection
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(|_| StateStoreError::Unavailable)?;
        let present = transaction
            .query_row(
                "SELECT 1 FROM license_state WHERE singleton = 1",
                [],
                |_| Ok(()),
            )
            .optional()
            .map_err(|_| StateStoreError::Unavailable)?;
        if present.is_some() {
            return Err(StateStoreError::Conflict);
        }
        let changed = transaction
            .execute(
                "INSERT INTO license_state
                 (singleton, revision, contract, state, state_sha256)
                 VALUES (1, ?1, ?2, ?3, ?4)",
                params![
                    revision,
                    STATE_CONTRACT,
                    state.state.as_slice(),
                    checksum.as_ref()
                ],
            )
            .map_err(|_| StateStoreError::Unavailable)?;
        if changed != 1 {
            return Err(StateStoreError::Conflict);
        }
        if let Some(keyring) = self.audit.as_ref() {
            audit::append(
                &transaction,
                keyring,
                state.revision,
                0,
                checksum,
                audit::AuditEvent::RestoreAnchor,
            )?;
        }
        transaction
            .commit()
            .map_err(|_| StateStoreError::Unavailable)
    }
}
