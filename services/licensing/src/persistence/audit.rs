//! HMAC-authenticated SQLite state mutation audit chain and export.

mod keys;
pub use keys::{
    load_license_audit_keyring, LicenseAuditKey, LicenseAuditKeyring, LicenseAuditSecretError,
    LicenseAuditSecretProvider,
};

use super::{StateStoreError, StoredLicenseState};
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use hmac::{Hmac, Mac};
use rusqlite::{params, Connection, OptionalExtension, Transaction};
use serde::Serialize;
use sha2::{Digest, Sha256};

const CONTRACT: &str = "SC-LICENSE-AUDIT-v1";
const MAC_BYTES: usize = 32;

#[derive(Clone, Copy)]
pub(super) enum AuditEvent {
    StateCommit,
    MigrationAnchor,
    RestoreAnchor,
}

impl AuditEvent {
    fn as_str(self) -> &'static str {
        match self {
            Self::StateCommit => "state-commit",
            Self::MigrationAnchor => "migration-anchor",
            Self::RestoreAnchor => "restore-anchor",
        }
    }

    fn parse(value: &str) -> Result<Self, StateStoreError> {
        match value {
            "state-commit" => Ok(Self::StateCommit),
            "migration-anchor" => Ok(Self::MigrationAnchor),
            "restore-anchor" => Ok(Self::RestoreAnchor),
            _ => Err(StateStoreError::Corrupt),
        }
    }
}

pub(super) fn migrate(
    connection: &mut Connection,
    keyring: &LicenseAuditKeyring,
) -> Result<(), StateStoreError> {
    let transaction = connection
        .transaction()
        .map_err(|_| StateStoreError::Unavailable)?;
    transaction
        .execute_batch(
            "CREATE TABLE IF NOT EXISTS license_audit (
               revision INTEGER PRIMARY KEY CHECK (revision > 0),
               previous_revision INTEGER NOT NULL CHECK (previous_revision >= 0),
               event TEXT NOT NULL CHECK (event IN ('state-commit','migration-anchor','restore-anchor')),
               key_id TEXT NOT NULL CHECK (length(key_id) > 0 AND length(key_id) <= 64),
               previous_mac BLOB NOT NULL CHECK (length(previous_mac) = 32),
               state_sha256 BLOB NOT NULL CHECK (length(state_sha256) = 32),
               mac BLOB NOT NULL CHECK (length(mac) = 32)
             ) STRICT;",
        )
        .map_err(|_| StateStoreError::Unavailable)?;
    let state = current_state(&transaction)?;
    let audit_count: i64 = transaction
        .query_row("SELECT count(*) FROM license_audit", [], |row| row.get(0))
        .map_err(|_| StateStoreError::Unavailable)?;
    if audit_count == 0 {
        if let Some((revision, state_hash)) = state {
            append(
                &transaction,
                keyring,
                revision,
                0,
                state_hash,
                AuditEvent::MigrationAnchor,
            )?;
        }
    } else {
        verify_connection(&transaction, keyring, state)?;
    }
    transaction
        .pragma_update(None, "user_version", 2_i64)
        .map_err(|_| StateStoreError::Unavailable)?;
    transaction
        .commit()
        .map_err(|_| StateStoreError::Unavailable)
}

pub(super) fn verify_schema(
    connection: &Connection,
    keyring: &LicenseAuditKeyring,
) -> Result<(), StateStoreError> {
    if !schema_present(connection)? {
        return Err(StateStoreError::Corrupt);
    }
    verify_connection(connection, keyring, current_state(connection)?)
}

pub(super) fn schema_present(connection: &Connection) -> Result<bool, StateStoreError> {
    connection
        .query_row(
            "SELECT 1 FROM sqlite_schema WHERE type = 'table' AND name = 'license_audit'",
            [],
            |_| Ok(()),
        )
        .optional()
        .map(|value| value.is_some())
        .map_err(|_| StateStoreError::Unavailable)
}

pub(super) fn verify(
    connection: &Connection,
    keyring: &LicenseAuditKeyring,
    state: Option<&StoredLicenseState>,
) -> Result<(), StateStoreError> {
    let expected = state.map(|state| {
        let hash: [u8; 32] = Sha256::digest(&state.state).into();
        (state.revision, hash)
    });
    verify_connection(connection, keyring, expected)
}

pub(super) fn verify_transaction(
    transaction: &Transaction<'_>,
    keyring: &LicenseAuditKeyring,
    state: Option<(u64, [u8; 32])>,
) -> Result<(), StateStoreError> {
    verify_connection(transaction, keyring, state)
}

pub(super) fn append(
    transaction: &Transaction<'_>,
    keyring: &LicenseAuditKeyring,
    revision: u64,
    previous_revision: u64,
    state_hash: [u8; 32],
    event: AuditEvent,
) -> Result<(), StateStoreError> {
    let previous_mac = if previous_revision == 0 {
        [0_u8; MAC_BYTES]
    } else {
        transaction
            .query_row(
                "SELECT mac FROM license_audit WHERE revision = ?1",
                [i64::try_from(previous_revision).map_err(|_| StateStoreError::Corrupt)?],
                |row| row.get::<_, Vec<u8>>(0),
            )
            .optional()
            .map_err(|_| StateStoreError::Unavailable)?
            .ok_or(StateStoreError::Corrupt)?
            .try_into()
            .map_err(|_| StateStoreError::Corrupt)?
    };
    let mac = calculate_mac(
        keyring.active(),
        revision,
        previous_revision,
        event,
        &previous_mac,
        &state_hash,
    )?;
    let changed = transaction
        .execute(
            "INSERT INTO license_audit
             (revision, previous_revision, event, key_id, previous_mac, state_sha256, mac)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
            params![
                i64::try_from(revision).map_err(|_| StateStoreError::RevisionExhausted)?,
                i64::try_from(previous_revision).map_err(|_| StateStoreError::Corrupt)?,
                event.as_str(),
                keyring.active().id(),
                previous_mac.as_ref(),
                state_hash.as_ref(),
                mac.as_ref(),
            ],
        )
        .map_err(|_| StateStoreError::Unavailable)?;
    if changed != 1 {
        return Err(StateStoreError::Conflict);
    }
    Ok(())
}

pub(super) fn export(
    connection: &Connection,
    keyring: &LicenseAuditKeyring,
) -> Result<Vec<u8>, StateStoreError> {
    let state = current_state(connection)?;
    let entries = read_entries(connection)?;
    verify_entries(&entries, keyring, state)?;
    serde_json::to_vec(&AuditExport {
        contract: CONTRACT,
        entries: entries.iter().map(AuditExportEntry::from).collect(),
    })
    .map_err(|_| StateStoreError::Unavailable)
}

fn verify_connection(
    connection: &Connection,
    keyring: &LicenseAuditKeyring,
    state: Option<(u64, [u8; 32])>,
) -> Result<(), StateStoreError> {
    let entries = read_entries(connection)?;
    verify_entries(&entries, keyring, state)
}

fn verify_entries(
    entries: &[AuditRow],
    keyring: &LicenseAuditKeyring,
    state: Option<(u64, [u8; 32])>,
) -> Result<(), StateStoreError> {
    if entries.is_empty() {
        return state
            .is_none()
            .then_some(())
            .ok_or(StateStoreError::Corrupt);
    }
    let mut previous_revision = 0;
    let mut previous_mac = [0_u8; MAC_BYTES];
    for row in entries {
        if row.previous_revision != previous_revision || row.previous_mac != previous_mac {
            return Err(StateStoreError::Corrupt);
        }
        let key = keyring.find(&row.key_id).ok_or(StateStoreError::Corrupt)?;
        verify_mac(
            key,
            row.revision,
            row.previous_revision,
            row.event,
            &row.previous_mac,
            &row.state_hash,
            &row.mac,
        )?;
        previous_revision = row.revision;
        previous_mac = row.mac;
    }
    let Some((state_revision, state_hash)) = state else {
        return Err(StateStoreError::Corrupt);
    };
    let last = entries.last().ok_or(StateStoreError::Corrupt)?;
    if last.revision != state_revision || last.state_hash != state_hash {
        return Err(StateStoreError::Corrupt);
    }
    Ok(())
}

fn read_entries(connection: &Connection) -> Result<Vec<AuditRow>, StateStoreError> {
    let mut statement = connection
        .prepare(
            "SELECT revision, previous_revision, event, key_id, previous_mac, state_sha256, mac
             FROM license_audit ORDER BY revision",
        )
        .map_err(|_| StateStoreError::Unavailable)?;
    let rows = statement
        .query_map([], |row| {
            Ok((
                row.get::<_, i64>(0)?,
                row.get::<_, i64>(1)?,
                row.get::<_, String>(2)?,
                row.get::<_, String>(3)?,
                row.get::<_, Vec<u8>>(4)?,
                row.get::<_, Vec<u8>>(5)?,
                row.get::<_, Vec<u8>>(6)?,
            ))
        })
        .map_err(|_| StateStoreError::Unavailable)?;
    rows.map(|row| {
        let (revision, previous_revision, event, key_id, previous_mac, state_hash, mac) =
            row.map_err(|_| StateStoreError::Unavailable)?;
        Ok(AuditRow {
            revision: u64::try_from(revision).map_err(|_| StateStoreError::Corrupt)?,
            previous_revision: u64::try_from(previous_revision)
                .map_err(|_| StateStoreError::Corrupt)?,
            event: AuditEvent::parse(&event)?,
            key_id: valid_identifier(&key_id)
                .then_some(key_id)
                .ok_or(StateStoreError::Corrupt)?,
            previous_mac: previous_mac
                .try_into()
                .map_err(|_| StateStoreError::Corrupt)?,
            state_hash: state_hash
                .try_into()
                .map_err(|_| StateStoreError::Corrupt)?,
            mac: mac.try_into().map_err(|_| StateStoreError::Corrupt)?,
        })
    })
    .collect()
}

fn current_state(connection: &Connection) -> Result<Option<(u64, [u8; 32])>, StateStoreError> {
    connection
        .query_row(
            "SELECT revision, state_sha256 FROM license_state WHERE singleton = 1",
            [],
            |row| Ok((row.get::<_, i64>(0)?, row.get::<_, Vec<u8>>(1)?)),
        )
        .optional()
        .map_err(|_| StateStoreError::Unavailable)?
        .map(|(revision, hash)| {
            Ok((
                u64::try_from(revision).map_err(|_| StateStoreError::Corrupt)?,
                hash.try_into().map_err(|_| StateStoreError::Corrupt)?,
            ))
        })
        .transpose()
}

fn calculate_mac(
    key: &LicenseAuditKey,
    revision: u64,
    previous_revision: u64,
    event: AuditEvent,
    previous_mac: &[u8; MAC_BYTES],
    state_hash: &[u8; 32],
) -> Result<[u8; MAC_BYTES], StateStoreError> {
    Ok(build_mac(
        key,
        revision,
        previous_revision,
        event,
        previous_mac,
        state_hash,
    )?
    .finalize()
    .into_bytes()
    .into())
}

fn verify_mac(
    key: &LicenseAuditKey,
    revision: u64,
    previous_revision: u64,
    event: AuditEvent,
    previous_mac: &[u8; MAC_BYTES],
    state_hash: &[u8; 32],
    expected: &[u8; MAC_BYTES],
) -> Result<(), StateStoreError> {
    build_mac(
        key,
        revision,
        previous_revision,
        event,
        previous_mac,
        state_hash,
    )?
    .verify_slice(expected)
    .map_err(|_| StateStoreError::Corrupt)
}

fn build_mac(
    key: &LicenseAuditKey,
    revision: u64,
    previous_revision: u64,
    event: AuditEvent,
    previous_mac: &[u8; MAC_BYTES],
    state_hash: &[u8; 32],
) -> Result<Hmac<Sha256>, StateStoreError> {
    let mut mac =
        Hmac::<Sha256>::new_from_slice(key.bytes()).map_err(|_| StateStoreError::Unavailable)?;
    mac.update(CONTRACT.as_bytes());
    mac.update(&revision.to_be_bytes());
    mac.update(&previous_revision.to_be_bytes());
    mac.update(&[u8::try_from(event.as_str().len()).map_err(|_| StateStoreError::Corrupt)?]);
    mac.update(event.as_str().as_bytes());
    mac.update(&[u8::try_from(key.id().len()).map_err(|_| StateStoreError::Corrupt)?]);
    mac.update(key.id().as_bytes());
    mac.update(previous_mac);
    mac.update(state_hash);
    Ok(mac)
}

struct AuditRow {
    revision: u64,
    previous_revision: u64,
    event: AuditEvent,
    key_id: String,
    previous_mac: [u8; MAC_BYTES],
    state_hash: [u8; 32],
    mac: [u8; MAC_BYTES],
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct AuditExport<'a> {
    contract: &'static str,
    entries: Vec<AuditExportEntry<'a>>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct AuditExportEntry<'a> {
    revision: u64,
    previous_revision: u64,
    event: &'static str,
    key_id: &'a str,
    previous_mac_base64_url: String,
    state_sha256_base64_url: String,
    mac_base64_url: String,
}

impl<'a> From<&'a AuditRow> for AuditExportEntry<'a> {
    fn from(row: &'a AuditRow) -> Self {
        Self {
            revision: row.revision,
            previous_revision: row.previous_revision,
            event: row.event.as_str(),
            key_id: &row.key_id,
            previous_mac_base64_url: URL_SAFE_NO_PAD.encode(row.previous_mac),
            state_sha256_base64_url: URL_SAFE_NO_PAD.encode(row.state_hash),
            mac_base64_url: URL_SAFE_NO_PAD.encode(row.mac),
        }
    }
}

fn valid_identifier(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 64
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-'))
}
