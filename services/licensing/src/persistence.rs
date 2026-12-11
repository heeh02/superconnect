use rusqlite::{params, Connection, OpenFlags, OptionalExtension, TransactionBehavior};
use sha2::{Digest, Sha256};
use std::path::{Component, Path, PathBuf};
use std::time::Duration;
use zeroize::Zeroize;

mod application;
mod audit;
mod backup;
mod restore;
pub use application::{DurableLicenseApplication, DurableLicenseError};
pub use audit::{
    load_license_audit_keyring, LicenseAuditKey, LicenseAuditKeyring, LicenseAuditSecretError,
    LicenseAuditSecretProvider,
};
pub use backup::{
    load_license_backup_keyring, open_license_state_backup, seal_license_state_backup,
    LicenseBackupEntropyError, LicenseBackupError, LicenseBackupKey, LicenseBackupKeyring,
    LicenseBackupNonceGenerator, LicenseBackupSecretError, LicenseBackupSecretProvider,
    OpenedLicenseStateBackup, SystemLicenseBackupNonce,
};

const STATE_CONTRACT: &str = "SC-LICENSE-STATE-v1";
pub(super) const MAX_STATE_BYTES: usize = 16 * 1024 * 1024;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum StateStoreError {
    Input,
    Unavailable,
    Conflict,
    Corrupt,
    RevisionExhausted,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct StoredLicenseState {
    revision: u64,
    state: Vec<u8>,
}

impl StoredLicenseState {
    pub fn new(revision: u64, state: Vec<u8>) -> Result<Self, StateStoreError> {
        if revision == 0 || state.is_empty() || state.len() > MAX_STATE_BYTES {
            return Err(StateStoreError::Input);
        }
        Ok(Self { revision, state })
    }

    pub fn revision(&self) -> u64 {
        self.revision
    }

    pub fn state(&self) -> &[u8] {
        &self.state
    }
}

impl Drop for StoredLicenseState {
    fn drop(&mut self) {
        self.state.zeroize();
    }
}

pub trait LicenseStateStore {
    fn load(&mut self) -> Result<Option<StoredLicenseState>, StateStoreError>;

    fn compare_and_swap(
        &mut self,
        expected_revision: u64,
        state: &[u8],
    ) -> Result<u64, StateStoreError>;
}

pub struct SqliteLicenseStateStore {
    connection: Connection,
    pub(super) audit: Option<LicenseAuditKeyring>,
}

impl SqliteLicenseStateStore {
    pub fn open(path: impl AsRef<Path>) -> Result<Self, StateStoreError> {
        let connection = open_connection(path.as_ref())?;
        Self::from_connection(connection, None)
    }

    pub fn open_with_audit_keyring(
        path: impl AsRef<Path>,
        audit: LicenseAuditKeyring,
    ) -> Result<Self, StateStoreError> {
        let connection = open_connection(path.as_ref())?;
        Self::from_connection(connection, Some(audit))
    }

    fn from_connection(
        mut connection: Connection,
        audit_keyring: Option<LicenseAuditKeyring>,
    ) -> Result<Self, StateStoreError> {
        connection
            .busy_timeout(Duration::from_secs(5))
            .map_err(|_| StateStoreError::Unavailable)?;
        connection
            .execute_batch(
                "PRAGMA foreign_keys = ON;
                 PRAGMA trusted_schema = OFF;
                 PRAGMA synchronous = FULL;
                 PRAGMA journal_mode = WAL;
                 CREATE TABLE IF NOT EXISTS license_state (
                   singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                   revision INTEGER NOT NULL CHECK (revision > 0),
                   contract TEXT NOT NULL CHECK (contract = 'SC-LICENSE-STATE-v1'),
                   state BLOB NOT NULL CHECK (length(state) > 0 AND length(state) <= 16777216),
                   state_sha256 BLOB NOT NULL CHECK (length(state_sha256) = 32)
                 ) STRICT;",
            )
            .map_err(|_| StateStoreError::Unavailable)?;
        let version: i64 = connection
            .pragma_query_value(None, "user_version", |row| row.get(0))
            .map_err(|_| StateStoreError::Unavailable)?;
        let audit_schema_present = audit::schema_present(&connection)?;
        match (&audit_keyring, version) {
            (None, _) if audit_schema_present => return Err(StateStoreError::Input),
            (None, 0) => connection
                .pragma_update(None, "user_version", 1_i64)
                .map_err(|_| StateStoreError::Unavailable)?,
            (None, 1) => {}
            (None, 2) => return Err(StateStoreError::Input),
            (Some(keyring), 0 | 1) => audit::migrate(&mut connection, keyring)?,
            (Some(keyring), 2) => audit::verify_schema(&connection, keyring)?,
            _ => return Err(StateStoreError::Corrupt),
        }
        Ok(Self {
            connection,
            audit: audit_keyring,
        })
    }

    pub fn export_audit_log(&self) -> Result<Vec<u8>, StateStoreError> {
        let keyring = self.audit.as_ref().ok_or(StateStoreError::Input)?;
        audit::export(&self.connection, keyring)
    }
}

fn open_connection(path: &Path) -> Result<Connection, StateStoreError> {
    let path = normalize_database_path(path)?;
    prepare_database_file(&path)?;
    Connection::open_with_flags(
        &path,
        OpenFlags::SQLITE_OPEN_READ_WRITE
            | OpenFlags::SQLITE_OPEN_CREATE
            | OpenFlags::SQLITE_OPEN_FULL_MUTEX
            | OpenFlags::SQLITE_OPEN_NOFOLLOW,
    )
    .map_err(|_| StateStoreError::Unavailable)
}

pub(crate) fn normalize_database_path(path: &Path) -> Result<PathBuf, StateStoreError> {
    if path.as_os_str().is_empty()
        || !matches!(path.components().next_back(), Some(Component::Normal(_)))
    {
        return Err(StateStoreError::Input);
    }
    let parent = path
        .parent()
        .filter(|value| !value.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    let parent = parent
        .canonicalize()
        .map_err(|_| StateStoreError::Unavailable)?;
    let file_name = path.file_name().ok_or(StateStoreError::Input)?;
    Ok(parent.join(file_name))
}

impl LicenseStateStore for SqliteLicenseStateStore {
    fn load(&mut self) -> Result<Option<StoredLicenseState>, StateStoreError> {
        let value = self
            .connection
            .query_row(
                "SELECT revision, contract, state, state_sha256
                 FROM license_state WHERE singleton = 1",
                [],
                |row| {
                    Ok((
                        row.get::<_, i64>(0)?,
                        row.get::<_, String>(1)?,
                        row.get::<_, Vec<u8>>(2)?,
                        row.get::<_, Vec<u8>>(3)?,
                    ))
                },
            )
            .optional()
            .map_err(|_| StateStoreError::Unavailable)?;
        let Some((revision, contract, state, checksum)) = value else {
            if let Some(keyring) = self.audit.as_ref() {
                audit::verify(&self.connection, keyring, None)?;
            }
            return Ok(None);
        };
        let revision = u64::try_from(revision).map_err(|_| StateStoreError::Corrupt)?;
        let expected_checksum: [u8; 32] = Sha256::digest(&state).into();
        if contract != STATE_CONTRACT
            || revision == 0
            || state.is_empty()
            || state.len() > MAX_STATE_BYTES
            || checksum.as_slice() != expected_checksum
        {
            return Err(StateStoreError::Corrupt);
        }
        let stored = StoredLicenseState { revision, state };
        if let Some(keyring) = self.audit.as_ref() {
            audit::verify(&self.connection, keyring, Some(&stored))?;
        }
        Ok(Some(stored))
    }

    fn compare_and_swap(
        &mut self,
        expected_revision: u64,
        state: &[u8],
    ) -> Result<u64, StateStoreError> {
        if state.is_empty() || state.len() > MAX_STATE_BYTES {
            return Err(StateStoreError::Input);
        }
        let next_revision = expected_revision
            .checked_add(1)
            .ok_or(StateStoreError::RevisionExhausted)?;
        let expected =
            i64::try_from(expected_revision).map_err(|_| StateStoreError::RevisionExhausted)?;
        let next = i64::try_from(next_revision).map_err(|_| StateStoreError::RevisionExhausted)?;
        let checksum: [u8; 32] = Sha256::digest(state).into();
        let transaction = self
            .connection
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(|_| StateStoreError::Unavailable)?;
        let current = transaction
            .query_row(
                "SELECT revision, state_sha256 FROM license_state WHERE singleton = 1",
                [],
                |row| Ok((row.get::<_, i64>(0)?, row.get::<_, Vec<u8>>(1)?)),
            )
            .optional()
            .map_err(|_| StateStoreError::Unavailable)?;
        if current.as_ref().map_or(0, |value| value.0) != expected {
            return Err(StateStoreError::Conflict);
        }
        if let Some(keyring) = self.audit.as_ref() {
            let state = current
                .as_ref()
                .map(|(revision, hash)| {
                    Ok((
                        u64::try_from(*revision).map_err(|_| StateStoreError::Corrupt)?,
                        hash.as_slice()
                            .try_into()
                            .map_err(|_| StateStoreError::Corrupt)?,
                    ))
                })
                .transpose()?;
            audit::verify_transaction(&transaction, keyring, state)?;
        }
        let changed = if current.is_none() {
            transaction.execute(
                "INSERT INTO license_state
                 (singleton, revision, contract, state, state_sha256)
                 VALUES (1, ?1, ?2, ?3, ?4)",
                params![next, STATE_CONTRACT, state, checksum.as_ref()],
            )
        } else {
            transaction.execute(
                "UPDATE license_state
                 SET revision = ?1, state = ?2, state_sha256 = ?3
                 WHERE singleton = 1 AND revision = ?4 AND contract = ?5",
                params![next, state, checksum.as_ref(), expected, STATE_CONTRACT],
            )
        }
        .map_err(|_| StateStoreError::Unavailable)?;
        if changed != 1 {
            return Err(StateStoreError::Conflict);
        }
        if let Some(keyring) = self.audit.as_ref() {
            audit::append(
                &transaction,
                keyring,
                next_revision,
                expected_revision,
                checksum,
                audit::AuditEvent::StateCommit,
            )?;
        }
        transaction
            .commit()
            .map_err(|_| StateStoreError::Unavailable)?;
        Ok(next_revision)
    }
}

#[cfg(unix)]
pub(crate) fn prepare_database_file(path: &Path) -> Result<(), StateStoreError> {
    use std::fs::OpenOptions;
    use std::os::unix::fs::{MetadataExt, OpenOptionsExt};

    match std::fs::symlink_metadata(path) {
        Ok(metadata) => {
            if !metadata.file_type().is_file() || metadata.mode() & 0o077 != 0 {
                return Err(StateStoreError::Input);
            }
        }
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(0o600)
                .open(path)
                .map_err(|_| StateStoreError::Unavailable)?;
        }
        Err(_) => return Err(StateStoreError::Unavailable),
    }
    Ok(())
}

#[cfg(not(unix))]
pub(crate) fn prepare_database_file(path: &Path) -> Result<(), StateStoreError> {
    if let Ok(metadata) = std::fs::symlink_metadata(path) {
        if !metadata.file_type().is_file() {
            return Err(StateStoreError::Input);
        }
    }
    Ok(())
}
