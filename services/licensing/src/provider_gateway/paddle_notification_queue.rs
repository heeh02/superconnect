//! Durable idempotency queue for verified Paddle reconciliation triggers.

use super::paddle_notification::PaddleNotificationTrigger;
use crate::persistence::{normalize_database_path, prepare_database_file};
use rusqlite::{params, Connection, OpenFlags, OptionalExtension, TransactionBehavior};
use std::path::{Path, PathBuf};
use std::time::Duration;
use zeroize::Zeroize;

const CONTRACT: &str = "SC-PADDLE-NOTIFICATION-QUEUE-v1";
const LEASE_TOKEN_BYTES: usize = 16;
const MAX_LEASE_SECONDS: u64 = 10 * 60;
const MAX_RETRY_SECONDS: u64 = 24 * 60 * 60;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PaddleNotificationQueueError {
    Input,
    Unavailable,
    Conflict,
    Corrupt,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PaddleNotificationEnqueueOutcome {
    Queued,
    AlreadyPresent,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PaddleNotificationQueueState {
    Pending,
    Leased,
    Completed,
    Dead,
}

pub struct PaddleNotificationLease {
    event_id: String,
    transaction_id: String,
    adjustment_id: Option<String>,
    occurred_at_sequence: u64,
    required_provider_sequence: u64,
    attempts: u32,
    lease_token: [u8; LEASE_TOKEN_BYTES],
}

impl PaddleNotificationLease {
    pub fn transaction_id(&self) -> &str {
        &self.transaction_id
    }

    pub fn occurred_at_sequence(&self) -> u64 {
        self.occurred_at_sequence
    }

    pub fn adjustment_id(&self) -> Option<&str> {
        self.adjustment_id.as_deref()
    }

    pub fn required_provider_sequence(&self) -> u64 {
        self.required_provider_sequence
    }

    pub fn attempts(&self) -> u32 {
        self.attempts
    }
}

impl Drop for PaddleNotificationLease {
    fn drop(&mut self) {
        self.event_id.zeroize();
        self.transaction_id.zeroize();
        if let Some(value) = self.adjustment_id.as_mut() {
            value.zeroize();
        }
        self.lease_token.zeroize();
    }
}

#[derive(Clone)]
pub struct SqlitePaddleNotificationQueue {
    path: PathBuf,
    maximum_retry_level: u32,
}

impl SqlitePaddleNotificationQueue {
    pub fn open(
        path: impl AsRef<Path>,
        maximum_retry_level: u32,
    ) -> Result<Self, PaddleNotificationQueueError> {
        if !(1..=100).contains(&maximum_retry_level) {
            return Err(PaddleNotificationQueueError::Input);
        }
        let path = normalize_database_path(path.as_ref()).map_err(map_state_error)?;
        prepare_database_file(&path).map_err(map_state_error)?;
        let queue = Self {
            path,
            maximum_retry_level,
        };
        queue.initialize()?;
        Ok(queue)
    }

    pub fn enqueue(
        &self,
        trigger: &PaddleNotificationTrigger,
        now_unix_seconds: u64,
    ) -> Result<PaddleNotificationEnqueueOutcome, PaddleNotificationQueueError> {
        let now = positive_i64(now_unix_seconds)?;
        let occurred = positive_i64(trigger.occurred_at_sequence())?;
        let required = positive_i64(trigger.required_provider_sequence())?;
        let mut connection = self.connection()?;
        let transaction = connection
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(|_| PaddleNotificationQueueError::Unavailable)?;
        let existing: Option<(String, Option<String>, i64, i64)> = transaction
            .query_row(
                "SELECT transaction_id, adjustment_id, occurred_at_sequence,
                        required_provider_sequence
                 FROM paddle_notification_queue WHERE event_id = ?1",
                [trigger.event_id()],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)),
            )
            .optional()
            .map_err(|_| PaddleNotificationQueueError::Unavailable)?;
        if let Some((transaction_id, adjustment_id, occurred_at_sequence, required_sequence)) =
            existing
        {
            if transaction_id != trigger.transaction_id()
                || adjustment_id.as_deref() != trigger.adjustment_id()
                || occurred_at_sequence != occurred
                || required_sequence != required
            {
                return Err(PaddleNotificationQueueError::Conflict);
            }
            transaction
                .commit()
                .map_err(|_| PaddleNotificationQueueError::Unavailable)?;
            return Ok(PaddleNotificationEnqueueOutcome::AlreadyPresent);
        }
        transaction
            .execute(
                "INSERT INTO paddle_notification_queue(
                   event_id, transaction_id, adjustment_id, occurred_at_sequence,
                   required_provider_sequence, state, attempts, available_at, lease_token,
                   lease_until, created_at, completed_at
                 ) VALUES (?1, ?2, ?3, ?4, ?5, 0, 0, ?6, NULL, NULL, ?6, NULL)",
                params![
                    trigger.event_id(),
                    trigger.transaction_id(),
                    trigger.adjustment_id(),
                    occurred,
                    required,
                    now
                ],
            )
            .map_err(|_| PaddleNotificationQueueError::Unavailable)?;
        transaction
            .commit()
            .map_err(|_| PaddleNotificationQueueError::Unavailable)?;
        Ok(PaddleNotificationEnqueueOutcome::Queued)
    }

    pub fn lease(
        &self,
        now_unix_seconds: u64,
        lease_seconds: u64,
    ) -> Result<Option<PaddleNotificationLease>, PaddleNotificationQueueError> {
        if !(1..=MAX_LEASE_SECONDS).contains(&lease_seconds) {
            return Err(PaddleNotificationQueueError::Input);
        }
        let now = positive_i64(now_unix_seconds)?;
        let lease_until = positive_i64(
            now_unix_seconds
                .checked_add(lease_seconds)
                .ok_or(PaddleNotificationQueueError::Input)?,
        )?;
        let mut token = [0_u8; LEASE_TOKEN_BYTES];
        getrandom::fill(&mut token).map_err(|_| PaddleNotificationQueueError::Unavailable)?;
        let mut connection = self.connection()?;
        let transaction = connection
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(|_| PaddleNotificationQueueError::Unavailable)?;
        let row: Option<(String, String, Option<String>, i64, i64, i64)> = transaction
            .query_row(
                "SELECT event_id, transaction_id, adjustment_id, occurred_at_sequence,
                        required_provider_sequence, attempts
                 FROM paddle_notification_queue
                 WHERE (state = 0 AND available_at <= ?1) OR
                   (state = 1 AND lease_until <= ?1)
                 ORDER BY available_at, created_at, event_id LIMIT 1",
                [now],
                |row| {
                    Ok((
                        row.get(0)?,
                        row.get(1)?,
                        row.get(2)?,
                        row.get(3)?,
                        row.get(4)?,
                        row.get(5)?,
                    ))
                },
            )
            .optional()
            .map_err(|_| PaddleNotificationQueueError::Unavailable)?;
        let Some((
            event_id,
            transaction_id,
            adjustment_id,
            occurred_at_sequence,
            required_provider_sequence,
            attempts,
        )) = row
        else {
            transaction
                .commit()
                .map_err(|_| PaddleNotificationQueueError::Unavailable)?;
            token.zeroize();
            return Ok(None);
        };
        let next_attempt = attempts
            .checked_add(1)
            .ok_or(PaddleNotificationQueueError::Corrupt)?
            .min(i64::from(self.maximum_retry_level));
        if transaction
            .execute(
                "UPDATE paddle_notification_queue
                 SET state = 1, attempts = ?1, lease_token = ?2, lease_until = ?3
                 WHERE event_id = ?4 AND state IN (0, 1)",
                params![next_attempt, token.as_slice(), lease_until, event_id],
            )
            .map_err(|_| PaddleNotificationQueueError::Unavailable)?
            != 1
        {
            return Err(PaddleNotificationQueueError::Conflict);
        }
        transaction
            .commit()
            .map_err(|_| PaddleNotificationQueueError::Unavailable)?;
        Ok(Some(PaddleNotificationLease {
            event_id,
            transaction_id,
            adjustment_id,
            occurred_at_sequence: u64::try_from(occurred_at_sequence)
                .map_err(|_| PaddleNotificationQueueError::Corrupt)?,
            required_provider_sequence: u64::try_from(required_provider_sequence)
                .map_err(|_| PaddleNotificationQueueError::Corrupt)?,
            attempts: u32::try_from(next_attempt)
                .map_err(|_| PaddleNotificationQueueError::Corrupt)?,
            lease_token: token,
        }))
    }

    pub fn complete(
        &self,
        lease: &PaddleNotificationLease,
        now_unix_seconds: u64,
    ) -> Result<(), PaddleNotificationQueueError> {
        self.finish(lease, now_unix_seconds, 2, None)
    }

    pub fn retry(
        &self,
        lease: &PaddleNotificationLease,
        now_unix_seconds: u64,
        delay_seconds: u64,
    ) -> Result<(), PaddleNotificationQueueError> {
        if delay_seconds == 0 || delay_seconds > MAX_RETRY_SECONDS {
            return Err(PaddleNotificationQueueError::Input);
        }
        let available_at = now_unix_seconds
            .checked_add(delay_seconds)
            .ok_or(PaddleNotificationQueueError::Input)?;
        self.finish(lease, now_unix_seconds, 0, Some(available_at))
    }

    pub fn dead_letter(
        &self,
        lease: &PaddleNotificationLease,
        now_unix_seconds: u64,
    ) -> Result<(), PaddleNotificationQueueError> {
        self.finish(lease, now_unix_seconds, 3, None)
    }

    pub fn state(
        &self,
        event_id: &str,
    ) -> Result<Option<PaddleNotificationQueueState>, PaddleNotificationQueueError> {
        let value: Option<i64> = self
            .connection()?
            .query_row(
                "SELECT state FROM paddle_notification_queue WHERE event_id = ?1",
                [event_id],
                |row| row.get(0),
            )
            .optional()
            .map_err(|_| PaddleNotificationQueueError::Unavailable)?;
        value.map(state_from_i64).transpose()
    }

    fn finish(
        &self,
        lease: &PaddleNotificationLease,
        now_unix_seconds: u64,
        state: i64,
        available_at: Option<u64>,
    ) -> Result<(), PaddleNotificationQueueError> {
        let now = positive_i64(now_unix_seconds)?;
        let available = positive_i64(available_at.unwrap_or(now_unix_seconds))?;
        let completed = (state == 2 || state == 3).then_some(now);
        let changed = self
            .connection()?
            .execute(
                "UPDATE paddle_notification_queue SET
                   state = ?1, available_at = ?2, lease_token = NULL, lease_until = NULL,
                   completed_at = ?3
                 WHERE event_id = ?4 AND state = 1 AND lease_token = ?5",
                params![
                    state,
                    available,
                    completed,
                    lease.event_id,
                    lease.lease_token.as_slice()
                ],
            )
            .map_err(|_| PaddleNotificationQueueError::Unavailable)?;
        if changed != 1 {
            return Err(PaddleNotificationQueueError::Conflict);
        }
        Ok(())
    }

    fn initialize(&self) -> Result<(), PaddleNotificationQueueError> {
        let connection = self.connection()?;
        connection
            .execute_batch(
                "PRAGMA foreign_keys = ON;
                 PRAGMA trusted_schema = OFF;
                 PRAGMA synchronous = FULL;
                 PRAGMA journal_mode = WAL;
                 CREATE TABLE IF NOT EXISTS paddle_notification_queue_meta (
                   singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                   contract TEXT NOT NULL
                 ) STRICT;
                 INSERT OR IGNORE INTO paddle_notification_queue_meta(singleton, contract)
                   VALUES (1, 'SC-PADDLE-NOTIFICATION-QUEUE-v1');
                 CREATE TABLE IF NOT EXISTS paddle_notification_queue (
                   event_id TEXT PRIMARY KEY NOT NULL,
                   transaction_id TEXT NOT NULL,
                   adjustment_id TEXT,
                   occurred_at_sequence INTEGER NOT NULL CHECK (occurred_at_sequence > 0),
                   required_provider_sequence INTEGER NOT NULL CHECK (required_provider_sequence > 0),
                   state INTEGER NOT NULL CHECK (state BETWEEN 0 AND 3),
                   attempts INTEGER NOT NULL CHECK (attempts >= 0),
                   available_at INTEGER NOT NULL CHECK (available_at > 0),
                   lease_token BLOB,
                   lease_until INTEGER,
                   created_at INTEGER NOT NULL CHECK (created_at > 0),
                   completed_at INTEGER,
                   CHECK (adjustment_id IS NULL OR length(adjustment_id) > 0),
                   CHECK ((state = 1 AND length(lease_token) = 16 AND lease_until > 0)
                     OR (state != 1 AND lease_token IS NULL AND lease_until IS NULL)),
                   CHECK ((state IN (2, 3) AND completed_at > 0)
                     OR (state IN (0, 1) AND completed_at IS NULL))
                 ) STRICT;
                 CREATE INDEX IF NOT EXISTS paddle_notification_queue_ready
                   ON paddle_notification_queue(state, available_at, created_at);",
            )
            .map_err(|_| PaddleNotificationQueueError::Unavailable)?;
        let contract: String = connection
            .query_row(
                "SELECT contract FROM paddle_notification_queue_meta WHERE singleton = 1",
                [],
                |row| row.get(0),
            )
            .map_err(|_| PaddleNotificationQueueError::Unavailable)?;
        if contract != CONTRACT {
            return Err(PaddleNotificationQueueError::Corrupt);
        }
        Ok(())
    }

    fn connection(&self) -> Result<Connection, PaddleNotificationQueueError> {
        let connection = Connection::open_with_flags(
            &self.path,
            OpenFlags::SQLITE_OPEN_READ_WRITE
                | OpenFlags::SQLITE_OPEN_CREATE
                | OpenFlags::SQLITE_OPEN_FULL_MUTEX
                | OpenFlags::SQLITE_OPEN_NOFOLLOW,
        )
        .map_err(|_| PaddleNotificationQueueError::Unavailable)?;
        connection
            .busy_timeout(Duration::from_secs(5))
            .map_err(|_| PaddleNotificationQueueError::Unavailable)?;
        Ok(connection)
    }
}

fn state_from_i64(
    value: i64,
) -> Result<PaddleNotificationQueueState, PaddleNotificationQueueError> {
    match value {
        0 => Ok(PaddleNotificationQueueState::Pending),
        1 => Ok(PaddleNotificationQueueState::Leased),
        2 => Ok(PaddleNotificationQueueState::Completed),
        3 => Ok(PaddleNotificationQueueState::Dead),
        _ => Err(PaddleNotificationQueueError::Corrupt),
    }
}

fn positive_i64(value: u64) -> Result<i64, PaddleNotificationQueueError> {
    i64::try_from(value)
        .ok()
        .filter(|value| *value > 0)
        .ok_or(PaddleNotificationQueueError::Input)
}

fn map_state_error(error: crate::persistence::StateStoreError) -> PaddleNotificationQueueError {
    match error {
        crate::persistence::StateStoreError::Input => PaddleNotificationQueueError::Input,
        crate::persistence::StateStoreError::Conflict => PaddleNotificationQueueError::Conflict,
        crate::persistence::StateStoreError::Corrupt => PaddleNotificationQueueError::Corrupt,
        crate::persistence::StateStoreError::Unavailable
        | crate::persistence::StateStoreError::RevisionExhausted => {
            PaddleNotificationQueueError::Unavailable
        }
    }
}
