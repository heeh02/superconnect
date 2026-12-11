//! Encrypted durable idempotency queue for verified AppGallery order-refresh triggers.

use super::app_gallery_notification::AppGalleryOrderRefreshTrigger;
use crate::persistence::{normalize_database_path, prepare_database_file};
use rusqlite::{params, Connection, OpenFlags, OptionalExtension, TransactionBehavior};
use std::path::Path;
use std::time::Duration;
use zeroize::{Zeroize, Zeroizing};

mod crypto;
use crypto::{
    aad, decode_row, encode_trigger, encrypt, positive_i64, random_array, EncryptedQueueRow,
};

const CONTRACT: &str = "SC-APPGALLERY-NOTIFICATION-QUEUE-v2";
const KEY_BYTES: usize = 32;
const MAX_KEY_ID_BYTES: usize = 64;
const LEASE_TOKEN_BYTES: usize = 16;
const MAX_LEASE_SECONDS: u64 = 10 * 60;
const MAX_RETRY_DELAY_SECONDS: u64 = 24 * 60 * 60;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AppGalleryNotificationQueueError {
    Input,
    Unavailable,
    Conflict,
    Corrupt,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AppGalleryNotificationEnqueueOutcome {
    Queued,
    AlreadyPresent,
}

pub struct AppGalleryNotificationQueueKey {
    key_id: String,
    bytes: [u8; KEY_BYTES],
}

impl AppGalleryNotificationQueueKey {
    pub fn new(
        key_id: String,
        bytes: [u8; KEY_BYTES],
    ) -> Result<Self, AppGalleryNotificationQueueError> {
        if !valid_key_id(&key_id) || bytes.iter().all(|value| *value == 0) {
            return Err(AppGalleryNotificationQueueError::Input);
        }
        Ok(Self { key_id, bytes })
    }
}

impl Drop for AppGalleryNotificationQueueKey {
    fn drop(&mut self) {
        self.key_id.zeroize();
        self.bytes.zeroize();
    }
}

pub struct AppGalleryNotificationQueueKeyring {
    active: AppGalleryNotificationQueueKey,
    historical: Vec<AppGalleryNotificationQueueKey>,
}

impl AppGalleryNotificationQueueKeyring {
    pub fn new(
        active: AppGalleryNotificationQueueKey,
        historical: Vec<AppGalleryNotificationQueueKey>,
    ) -> Result<Self, AppGalleryNotificationQueueError> {
        if historical.len() > 7
            || historical.iter().enumerate().any(|(index, key)| {
                key.key_id == active.key_id
                    || historical[..index]
                        .iter()
                        .any(|previous| previous.key_id == key.key_id)
            })
        {
            return Err(AppGalleryNotificationQueueError::Input);
        }
        Ok(Self { active, historical })
    }

    fn active(&self) -> &AppGalleryNotificationQueueKey {
        &self.active
    }

    fn find(&self, key_id: &str) -> Option<&AppGalleryNotificationQueueKey> {
        if self.active.key_id == key_id {
            Some(&self.active)
        } else {
            self.historical.iter().find(|key| key.key_id == key_id)
        }
    }
}

pub struct AppGalleryNotificationLease {
    lease_token: [u8; LEASE_TOKEN_BYTES],
    trigger: AppGalleryOrderRefreshTrigger,
    attempts: u32,
}

impl AppGalleryNotificationLease {
    pub fn trigger(&self) -> &AppGalleryOrderRefreshTrigger {
        &self.trigger
    }

    pub fn attempts(&self) -> u32 {
        self.attempts
    }
}

impl Drop for AppGalleryNotificationLease {
    fn drop(&mut self) {
        self.lease_token.zeroize();
    }
}

pub struct SqliteAppGalleryNotificationQueue {
    connection: Connection,
    keyring: AppGalleryNotificationQueueKeyring,
    maximum_attempts: u32,
}

impl SqliteAppGalleryNotificationQueue {
    pub fn open(
        path: impl AsRef<Path>,
        keyring: AppGalleryNotificationQueueKeyring,
        maximum_attempts: u32,
    ) -> Result<Self, AppGalleryNotificationQueueError> {
        if !(1..=100).contains(&maximum_attempts) {
            return Err(AppGalleryNotificationQueueError::Input);
        }
        let path = normalize_database_path(path.as_ref()).map_err(map_state_error)?;
        prepare_database_file(&path).map_err(map_state_error)?;
        let connection = Connection::open_with_flags(
            path,
            OpenFlags::SQLITE_OPEN_READ_WRITE
                | OpenFlags::SQLITE_OPEN_CREATE
                | OpenFlags::SQLITE_OPEN_FULL_MUTEX
                | OpenFlags::SQLITE_OPEN_NOFOLLOW,
        )
        .map_err(|_| AppGalleryNotificationQueueError::Unavailable)?;
        connection
            .busy_timeout(Duration::from_secs(5))
            .map_err(|_| AppGalleryNotificationQueueError::Unavailable)?;
        connection
            .execute_batch(
                "PRAGMA foreign_keys = ON;
                 PRAGMA trusted_schema = OFF;
                 PRAGMA synchronous = FULL;
                 PRAGMA journal_mode = WAL;
                 PRAGMA secure_delete = ON;
                 CREATE TABLE IF NOT EXISTS appgallery_notification_queue_meta (
                   singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                   contract TEXT NOT NULL
                 ) STRICT;
                 INSERT OR IGNORE INTO appgallery_notification_queue_meta(singleton, contract)
                   VALUES (1, 'SC-APPGALLERY-NOTIFICATION-QUEUE-v2');
                 CREATE TABLE IF NOT EXISTS appgallery_notification_queue (
                   request_id TEXT PRIMARY KEY NOT NULL,
                   key_id TEXT NOT NULL CHECK (length(key_id) BETWEEN 1 AND 64),
                   jws_sha256 BLOB NOT NULL CHECK (length(jws_sha256) = 32),
                   signed_time_millis INTEGER NOT NULL CHECK (signed_time_millis > 0),
                   state INTEGER NOT NULL CHECK (state BETWEEN 0 AND 3),
                   nonce BLOB,
                   ciphertext BLOB,
                   tag BLOB,
                   attempts INTEGER NOT NULL CHECK (attempts >= 0),
                   available_at INTEGER NOT NULL CHECK (available_at > 0),
                   lease_token BLOB,
                   lease_until INTEGER,
                   created_at INTEGER NOT NULL CHECK (created_at > 0),
                   completed_at INTEGER,
                   CHECK (
                     (state = 2 AND nonce IS NULL AND ciphertext IS NULL AND tag IS NULL) OR
                     (state != 2 AND length(nonce) = 12 AND length(ciphertext) BETWEEN 1 AND 4096
                       AND length(tag) = 16)
                   ),
                   CHECK (
                     (state = 1 AND length(lease_token) = 16 AND lease_until > 0) OR
                     (state != 1 AND lease_token IS NULL AND lease_until IS NULL)
                   ),
                   CHECK (
                     (state IN (2, 3) AND completed_at > 0) OR
                     (state IN (0, 1) AND completed_at IS NULL)
                   )
                 ) STRICT;
                 CREATE INDEX IF NOT EXISTS appgallery_notification_queue_ready
                   ON appgallery_notification_queue(state, available_at, created_at);",
            )
            .map_err(|_| AppGalleryNotificationQueueError::Unavailable)?;
        let contract: String = connection
            .query_row(
                "SELECT contract FROM appgallery_notification_queue_meta WHERE singleton = 1",
                [],
                |row| row.get(0),
            )
            .map_err(|_| AppGalleryNotificationQueueError::Unavailable)?;
        if contract != CONTRACT {
            return Err(AppGalleryNotificationQueueError::Corrupt);
        }
        Ok(Self {
            connection,
            keyring,
            maximum_attempts,
        })
    }

    pub fn enqueue(
        &mut self,
        trigger: &AppGalleryOrderRefreshTrigger,
        now_unix_seconds: u64,
    ) -> Result<AppGalleryNotificationEnqueueOutcome, AppGalleryNotificationQueueError> {
        let now = positive_i64(now_unix_seconds)?;
        let digest = trigger.authority_jws_sha256();
        let transaction = self
            .connection
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(|_| AppGalleryNotificationQueueError::Unavailable)?;
        let existing: Option<Vec<u8>> = transaction
            .query_row(
                "SELECT jws_sha256 FROM appgallery_notification_queue WHERE request_id = ?1",
                [trigger.notification_request_id()],
                |row| row.get(0),
            )
            .optional()
            .map_err(|_| AppGalleryNotificationQueueError::Unavailable)?;
        if let Some(existing) = existing {
            let outcome = if existing.as_slice() == digest {
                AppGalleryNotificationEnqueueOutcome::AlreadyPresent
            } else {
                return Err(AppGalleryNotificationQueueError::Conflict);
            };
            transaction
                .commit()
                .map_err(|_| AppGalleryNotificationQueueError::Unavailable)?;
            return Ok(outcome);
        }
        let signed_time = positive_i64(trigger.signed_time_millis())?;
        let mut plaintext = encode_trigger(trigger)?;
        let nonce = random_array::<12>()?;
        let active_key = self.keyring.active();
        let aad = aad(
            &active_key.key_id,
            trigger.notification_request_id(),
            digest,
            trigger.signed_time_millis(),
        )?;
        let tag = encrypt(active_key, &nonce, &aad, &mut plaintext)?;
        transaction
            .execute(
                "INSERT INTO appgallery_notification_queue(
                   request_id, key_id, jws_sha256, signed_time_millis, state, nonce, ciphertext, tag,
                   attempts, available_at, lease_token, lease_until, created_at, completed_at
                 ) VALUES (?1, ?2, ?3, ?4, 0, ?5, ?6, ?7, 0, ?8, NULL, NULL, ?8, NULL)",
                params![
                    trigger.notification_request_id(),
                    active_key.key_id,
                    digest.as_slice(),
                    signed_time,
                    nonce.as_slice(),
                    plaintext.as_slice(),
                    tag.as_slice(),
                    now,
                ],
            )
            .map_err(|error| {
                if error.sqlite_error_code() == Some(rusqlite::ErrorCode::ConstraintViolation) {
                    AppGalleryNotificationQueueError::Conflict
                } else {
                    AppGalleryNotificationQueueError::Unavailable
                }
            })?;
        transaction
            .commit()
            .map_err(|_| AppGalleryNotificationQueueError::Unavailable)?;
        Ok(AppGalleryNotificationEnqueueOutcome::Queued)
    }

    pub fn lease_next(
        &mut self,
        now_unix_seconds: u64,
        lease_seconds: u64,
    ) -> Result<Option<AppGalleryNotificationLease>, AppGalleryNotificationQueueError> {
        if !(1..=MAX_LEASE_SECONDS).contains(&lease_seconds) {
            return Err(AppGalleryNotificationQueueError::Input);
        }
        let now = positive_i64(now_unix_seconds)?;
        let lease_until = positive_i64(
            now_unix_seconds
                .checked_add(lease_seconds)
                .ok_or(AppGalleryNotificationQueueError::Input)?,
        )?;
        let transaction = self
            .connection
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(|_| AppGalleryNotificationQueueError::Unavailable)?;
        transaction
            .execute(
                "UPDATE appgallery_notification_queue
                 SET state = 3, lease_token = NULL, lease_until = NULL, completed_at = ?1
                 WHERE state IN (0, 1) AND attempts >= ?2
                   AND (state = 0 OR lease_until <= ?1)",
                params![now, i64::from(self.maximum_attempts)],
            )
            .map_err(|_| AppGalleryNotificationQueueError::Unavailable)?;
        let row = transaction
            .query_row(
                "SELECT request_id, key_id, jws_sha256, signed_time_millis, nonce, ciphertext, tag, attempts
                 FROM appgallery_notification_queue
                 WHERE attempts < ?2 AND (
                   (state = 0 AND available_at <= ?1) OR
                   (state = 1 AND lease_until <= ?1)
                 ) ORDER BY created_at, request_id LIMIT 1",
                params![now, i64::from(self.maximum_attempts)],
                |row| {
                    Ok((
                        row.get::<_, String>(0)?,
                        row.get::<_, String>(1)?,
                        row.get::<_, Vec<u8>>(2)?,
                        row.get::<_, i64>(3)?,
                        row.get::<_, Vec<u8>>(4)?,
                        row.get::<_, Vec<u8>>(5)?,
                        row.get::<_, Vec<u8>>(6)?,
                        row.get::<_, i64>(7)?,
                    ))
                },
            )
            .optional()
            .map_err(|_| AppGalleryNotificationQueueError::Unavailable)?;
        let Some((request_id, key_id, digest, signed_time, nonce, ciphertext, tag, attempts)) = row
        else {
            transaction
                .commit()
                .map_err(|_| AppGalleryNotificationQueueError::Unavailable)?;
            return Ok(None);
        };
        let mut ciphertext = Zeroizing::new(ciphertext);
        let decoded = decode_row(
            &self.keyring,
            EncryptedQueueRow {
                key_id: &key_id,
                request_id: &request_id,
                digest: &digest,
                signed_time_millis: signed_time,
                nonce: &nonce,
                ciphertext: &mut ciphertext,
                tag: &tag,
            },
        );
        let trigger = decoded?;
        let lease_token = random_array::<LEASE_TOKEN_BYTES>()?;
        let changed = transaction
            .execute(
                "UPDATE appgallery_notification_queue
                 SET state = 1, attempts = attempts + 1, lease_token = ?2, lease_until = ?3
                 WHERE request_id = ?1",
                params![request_id, lease_token.as_slice(), lease_until],
            )
            .map_err(|_| AppGalleryNotificationQueueError::Unavailable)?;
        if changed != 1 {
            return Err(AppGalleryNotificationQueueError::Conflict);
        }
        transaction
            .commit()
            .map_err(|_| AppGalleryNotificationQueueError::Unavailable)?;
        Ok(Some(AppGalleryNotificationLease {
            lease_token,
            trigger,
            attempts: u32::try_from(attempts + 1)
                .map_err(|_| AppGalleryNotificationQueueError::Corrupt)?,
        }))
    }

    pub fn acknowledge(
        &mut self,
        lease: AppGalleryNotificationLease,
        now_unix_seconds: u64,
    ) -> Result<(), AppGalleryNotificationQueueError> {
        self.finish_lease(lease, now_unix_seconds, 2, 0)
    }

    pub fn retry(
        &mut self,
        lease: AppGalleryNotificationLease,
        now_unix_seconds: u64,
        delay_seconds: u64,
    ) -> Result<(), AppGalleryNotificationQueueError> {
        if delay_seconds > MAX_RETRY_DELAY_SECONDS {
            return Err(AppGalleryNotificationQueueError::Input);
        }
        self.finish_lease(lease, now_unix_seconds, 0, delay_seconds)
    }

    pub fn dead_letter(
        &mut self,
        lease: AppGalleryNotificationLease,
        now_unix_seconds: u64,
    ) -> Result<(), AppGalleryNotificationQueueError> {
        self.finish_lease(lease, now_unix_seconds, 3, 0)
    }

    pub fn prune_completed_before(
        &mut self,
        before_unix_seconds: u64,
    ) -> Result<usize, AppGalleryNotificationQueueError> {
        let before = positive_i64(before_unix_seconds)?;
        self.connection
            .execute(
                "DELETE FROM appgallery_notification_queue
                 WHERE state = 2 AND completed_at < ?1",
                [before],
            )
            .map_err(|_| AppGalleryNotificationQueueError::Unavailable)
    }

    fn finish_lease(
        &mut self,
        lease: AppGalleryNotificationLease,
        now_unix_seconds: u64,
        state: i64,
        delay_seconds: u64,
    ) -> Result<(), AppGalleryNotificationQueueError> {
        let now = positive_i64(now_unix_seconds)?;
        let available_at = positive_i64(
            now_unix_seconds
                .checked_add(delay_seconds)
                .ok_or(AppGalleryNotificationQueueError::Input)?,
        )?;
        let request_id = lease.trigger.notification_request_id();
        let changed = if state == 2 {
            self.connection.execute(
                "UPDATE appgallery_notification_queue
                 SET state = 2, nonce = NULL, ciphertext = NULL, tag = NULL,
                     lease_token = NULL, lease_until = NULL, completed_at = ?3
                 WHERE request_id = ?1 AND state = 1 AND lease_token = ?2",
                params![request_id, lease.lease_token.as_slice(), now],
            )
        } else {
            self.connection.execute(
                "UPDATE appgallery_notification_queue
                 SET state = ?3, available_at = ?4, lease_token = NULL, lease_until = NULL,
                     completed_at = CASE WHEN ?3 = 3 THEN ?5 ELSE NULL END
                 WHERE request_id = ?1 AND state = 1 AND lease_token = ?2",
                params![
                    request_id,
                    lease.lease_token.as_slice(),
                    state,
                    available_at,
                    now,
                ],
            )
        }
        .map_err(|_| AppGalleryNotificationQueueError::Unavailable)?;
        if changed == 1 {
            Ok(())
        } else {
            Err(AppGalleryNotificationQueueError::Conflict)
        }
    }
}

fn map_state_error(error: crate::persistence::StateStoreError) -> AppGalleryNotificationQueueError {
    match error {
        crate::persistence::StateStoreError::Input => AppGalleryNotificationQueueError::Input,
        crate::persistence::StateStoreError::Corrupt => AppGalleryNotificationQueueError::Corrupt,
        crate::persistence::StateStoreError::Conflict
        | crate::persistence::StateStoreError::RevisionExhausted
        | crate::persistence::StateStoreError::Unavailable => {
            AppGalleryNotificationQueueError::Unavailable
        }
    }
}

fn valid_key_id(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= MAX_KEY_ID_BYTES
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'_' | b'-'))
}
