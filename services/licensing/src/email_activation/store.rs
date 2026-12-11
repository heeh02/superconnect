use super::owner::MAX_CODE_ATTEMPTS;
use crate::domain::AccountSubject;
use crate::persistence::{normalize_database_path, prepare_database_file};
use crate::StateStoreError;
use rusqlite::{params, Connection, OpenFlags, OptionalExtension, TransactionBehavior};
use std::collections::BTreeMap;
use std::path::Path;
use std::time::Duration;
use zeroize::Zeroize;

pub(super) struct PendingCode {
    pub subject: AccountSubject,
    pub verifier: [u8; 32],
    pub issued_at: u64,
    pub expires_at: u64,
    pub failed_attempts: u8,
}

impl Clone for PendingCode {
    fn clone(&self) -> Self {
        Self {
            subject: self.subject.clone(),
            verifier: self.verifier,
            issued_at: self.issued_at,
            expires_at: self.expires_at,
            failed_attempts: self.failed_attempts,
        }
    }
}

impl Drop for PendingCode {
    fn drop(&mut self) {
        self.verifier.zeroize();
    }
}

pub(super) enum PendingCodeStore {
    Memory {
        pending: BTreeMap<String, PendingCode>,
        active_by_subject: BTreeMap<String, String>,
    },
    Sqlite(Connection),
}

impl PendingCodeStore {
    pub fn memory() -> Self {
        Self::Memory {
            pending: BTreeMap::new(),
            active_by_subject: BTreeMap::new(),
        }
    }

    pub fn sqlite(path: impl AsRef<Path>) -> Result<Self, StateStoreError> {
        let path = normalize_database_path(path.as_ref())?;
        prepare_database_file(&path)?;
        let connection = Connection::open_with_flags(
            path,
            OpenFlags::SQLITE_OPEN_READ_WRITE
                | OpenFlags::SQLITE_OPEN_CREATE
                | OpenFlags::SQLITE_OPEN_FULL_MUTEX
                | OpenFlags::SQLITE_OPEN_NOFOLLOW,
        )
        .map_err(|_| StateStoreError::Unavailable)?;
        connection
            .busy_timeout(Duration::from_secs(5))
            .map_err(|_| StateStoreError::Unavailable)?;
        connection
            .execute_batch(
                "PRAGMA foreign_keys = ON;
                 PRAGMA trusted_schema = OFF;
                 PRAGMA synchronous = FULL;
                 PRAGMA journal_mode = WAL;
                 CREATE TABLE IF NOT EXISTS email_activation_pending (
                   request_id TEXT PRIMARY KEY
                     CHECK (length(request_id) BETWEEN 4 AND 64),
                   subject TEXT NOT NULL UNIQUE
                     CHECK (length(subject) BETWEEN 1 AND 256),
                   verifier BLOB NOT NULL CHECK (length(verifier) = 32),
                   issued_at INTEGER NOT NULL CHECK (issued_at > 0),
                   expires_at INTEGER NOT NULL CHECK (expires_at >= issued_at),
                   failed_attempts INTEGER NOT NULL
                     CHECK (failed_attempts BETWEEN 0 AND 4)
                 ) STRICT;",
            )
            .map_err(|_| StateStoreError::Unavailable)?;
        Ok(Self::Sqlite(connection))
    }

    pub fn purge_expired(&mut self, now: u64) -> Result<(), StateStoreError> {
        match self {
            Self::Memory {
                pending,
                active_by_subject,
            } => {
                let expired = pending
                    .iter()
                    .filter_map(|(id, value)| (now > value.expires_at).then_some(id.clone()))
                    .collect::<Vec<_>>();
                for id in expired {
                    remove_memory(pending, active_by_subject, &id);
                }
                Ok(())
            }
            Self::Sqlite(connection) => {
                let now = sqlite_time(now)?;
                connection
                    .execute(
                        "DELETE FROM email_activation_pending WHERE expires_at < ?1",
                        [now],
                    )
                    .map_err(|_| StateStoreError::Unavailable)?;
                Ok(())
            }
        }
    }

    pub fn active_for_subject(
        &mut self,
        subject: &AccountSubject,
    ) -> Result<Option<(String, PendingCode)>, StateStoreError> {
        match self {
            Self::Memory {
                pending,
                active_by_subject,
            } => Ok(active_by_subject
                .get(subject.as_str())
                .and_then(|id| pending.get(id).map(|value| (id.clone(), value.clone())))),
            Self::Sqlite(connection) => connection
                .query_row(
                    "SELECT request_id, subject, verifier, issued_at, expires_at, failed_attempts
                     FROM email_activation_pending WHERE subject = ?1",
                    [subject.as_str()],
                    decode_pending,
                )
                .optional()
                .map_err(|_| StateStoreError::Unavailable)?
                .map(parse_pending)
                .transpose(),
        }
    }

    pub fn count(&self) -> Result<usize, StateStoreError> {
        match self {
            Self::Memory { pending, .. } => Ok(pending.len()),
            Self::Sqlite(connection) => {
                let count: i64 = connection
                    .query_row("SELECT COUNT(*) FROM email_activation_pending", [], |row| {
                        row.get(0)
                    })
                    .map_err(|_| StateStoreError::Unavailable)?;
                usize::try_from(count).map_err(|_| StateStoreError::Corrupt)
            }
        }
    }

    pub fn contains(&self, request_id: &str) -> Result<bool, StateStoreError> {
        match self {
            Self::Memory { pending, .. } => Ok(pending.contains_key(request_id)),
            Self::Sqlite(connection) => connection
                .query_row(
                    "SELECT 1 FROM email_activation_pending WHERE request_id = ?1",
                    [request_id],
                    |_| Ok(()),
                )
                .optional()
                .map(|value| value.is_some())
                .map_err(|_| StateStoreError::Unavailable),
        }
    }

    pub fn insert(
        &mut self,
        request_id: String,
        pending_code: PendingCode,
    ) -> Result<(), StateStoreError> {
        match self {
            Self::Memory {
                pending,
                active_by_subject,
            } => {
                active_by_subject
                    .insert(pending_code.subject.as_str().to_owned(), request_id.clone());
                pending.insert(request_id, pending_code);
                Ok(())
            }
            Self::Sqlite(connection) => {
                let issued_at = sqlite_time(pending_code.issued_at)?;
                let expires_at = sqlite_time(pending_code.expires_at)?;
                connection
                    .execute(
                        "INSERT INTO email_activation_pending
                         (request_id, subject, verifier, issued_at, expires_at, failed_attempts)
                         VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
                        params![
                            request_id,
                            pending_code.subject.as_str(),
                            pending_code.verifier.as_ref(),
                            issued_at,
                            expires_at,
                            i64::from(pending_code.failed_attempts),
                        ],
                    )
                    .map_err(|_| StateStoreError::Unavailable)?;
                Ok(())
            }
        }
    }

    pub fn load(&self, request_id: &str) -> Result<Option<PendingCode>, StateStoreError> {
        match self {
            Self::Memory { pending, .. } => Ok(pending.get(request_id).cloned()),
            Self::Sqlite(connection) => connection
                .query_row(
                    "SELECT request_id, subject, verifier, issued_at, expires_at, failed_attempts
                     FROM email_activation_pending WHERE request_id = ?1",
                    [request_id],
                    decode_pending,
                )
                .optional()
                .map_err(|_| StateStoreError::Unavailable)?
                .map(parse_pending)
                .transpose()
                .map(|value| value.map(|(_, pending)| pending)),
        }
    }

    pub fn record_failed_attempt(&mut self, request_id: &str) -> Result<(), StateStoreError> {
        match self {
            Self::Memory {
                pending,
                active_by_subject,
            } => {
                let exhausted = pending.get_mut(request_id).is_some_and(|value| {
                    value.failed_attempts = value.failed_attempts.saturating_add(1);
                    value.failed_attempts >= MAX_CODE_ATTEMPTS
                });
                if exhausted {
                    remove_memory(pending, active_by_subject, request_id);
                }
                Ok(())
            }
            Self::Sqlite(connection) => {
                let transaction = connection
                    .transaction_with_behavior(TransactionBehavior::Immediate)
                    .map_err(|_| StateStoreError::Unavailable)?;
                let last_retry = i64::from(MAX_CODE_ATTEMPTS - 1);
                let exhausted = transaction
                    .execute(
                        "DELETE FROM email_activation_pending
                         WHERE request_id = ?1 AND failed_attempts = ?2",
                        params![request_id, last_retry],
                    )
                    .map_err(|_| StateStoreError::Unavailable)?;
                if exhausted == 0 {
                    transaction
                        .execute(
                            "UPDATE email_activation_pending
                             SET failed_attempts = failed_attempts + 1
                             WHERE request_id = ?1 AND failed_attempts < ?2",
                            params![request_id, last_retry],
                        )
                        .map_err(|_| StateStoreError::Unavailable)?;
                }
                transaction
                    .commit()
                    .map_err(|_| StateStoreError::Unavailable)
            }
        }
    }

    pub fn remove(&mut self, request_id: &str) -> Result<bool, StateStoreError> {
        match self {
            Self::Memory {
                pending,
                active_by_subject,
            } => Ok(remove_memory(pending, active_by_subject, request_id)),
            Self::Sqlite(connection) => connection
                .execute(
                    "DELETE FROM email_activation_pending WHERE request_id = ?1",
                    [request_id],
                )
                .map(|changed| changed == 1)
                .map_err(|_| StateStoreError::Unavailable),
        }
    }
}

fn remove_memory(
    pending: &mut BTreeMap<String, PendingCode>,
    active_by_subject: &mut BTreeMap<String, String>,
    request_id: &str,
) -> bool {
    let Some(value) = pending.remove(request_id) else {
        return false;
    };
    if active_by_subject
        .get(value.subject.as_str())
        .is_some_and(|value| value == request_id)
    {
        active_by_subject.remove(value.subject.as_str());
    }
    true
}

type StoredPendingCode = (String, String, Vec<u8>, i64, i64, i64);

fn decode_pending(row: &rusqlite::Row<'_>) -> rusqlite::Result<StoredPendingCode> {
    Ok((
        row.get(0)?,
        row.get(1)?,
        row.get(2)?,
        row.get(3)?,
        row.get(4)?,
        row.get(5)?,
    ))
}

fn parse_pending(stored: StoredPendingCode) -> Result<(String, PendingCode), StateStoreError> {
    let (request_id, subject, mut verifier, issued_at, expires_at, failed_attempts) = stored;
    let parsed = (|| {
        let verifier: [u8; 32] = verifier
            .as_slice()
            .try_into()
            .map_err(|_| StateStoreError::Corrupt)?;
        Ok((
            request_id,
            PendingCode {
                subject: AccountSubject::parse(subject).map_err(|_| StateStoreError::Corrupt)?,
                verifier,
                issued_at: u64::try_from(issued_at).map_err(|_| StateStoreError::Corrupt)?,
                expires_at: u64::try_from(expires_at).map_err(|_| StateStoreError::Corrupt)?,
                failed_attempts: u8::try_from(failed_attempts)
                    .map_err(|_| StateStoreError::Corrupt)?,
            },
        ))
    })();
    verifier.zeroize();
    parsed
}

fn sqlite_time(value: u64) -> Result<i64, StateStoreError> {
    i64::try_from(value).map_err(|_| StateStoreError::Input)
}
