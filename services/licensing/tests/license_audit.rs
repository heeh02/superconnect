use rusqlite::Connection;
use serde_json::Value;
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use superconnect_license_service_domain::{
    load_license_audit_keyring, LicenseAuditKey, LicenseAuditKeyring, LicenseAuditSecretError,
    LicenseAuditSecretProvider, LicenseStateStore, SqliteLicenseStateStore, StateStoreError,
    StoredLicenseState,
};
use zeroize::Zeroizing;

static TEMP_COUNTER: AtomicU64 = AtomicU64::new(1);

struct Keys(BTreeMap<String, Vec<u8>>);

impl LicenseAuditSecretProvider for Keys {
    fn load_audit_key(&self, key_id: &str) -> Result<Zeroizing<Vec<u8>>, LicenseAuditSecretError> {
        self.0
            .get(key_id)
            .cloned()
            .map(Zeroizing::new)
            .ok_or(LicenseAuditSecretError::Rejected)
    }
}

#[test]
fn authenticated_audit_chain_exports_no_state_and_survives_restart() {
    let path = temporary_database();
    let mut store = SqliteLicenseStateStore::open_with_audit_keyring(&path, keyring_v1()).unwrap();
    assert_eq!(
        1,
        store.compare_and_swap(0, b"sensitive-state-one").unwrap()
    );
    assert_eq!(
        2,
        store.compare_and_swap(1, b"sensitive-state-two").unwrap()
    );
    let export = store.export_audit_log().unwrap();
    assert!(!export
        .windows(b"sensitive-state-one".len())
        .any(|window| window == b"sensitive-state-one"));
    let document: Value = serde_json::from_slice(&export).unwrap();
    assert_eq!("SC-LICENSE-AUDIT-v1", document["contract"]);
    assert_eq!(2, document["entries"].as_array().unwrap().len());
    drop(store);

    let mut reopened =
        SqliteLicenseStateStore::open_with_audit_keyring(&path, keyring_v1()).unwrap();
    assert_eq!(2, reopened.load().unwrap().unwrap().revision());
    drop(reopened);
    cleanup(&path);
}

#[test]
fn audit_tamper_and_missing_historical_key_fail_closed() {
    let path = temporary_database();
    let mut store = SqliteLicenseStateStore::open_with_audit_keyring(&path, keyring_v1()).unwrap();
    store.compare_and_swap(0, b"state-one").unwrap();
    drop(store);

    let connection = Connection::open(&path).unwrap();
    connection
        .execute(
            "UPDATE license_audit SET mac = zeroblob(32) WHERE revision = 1",
            [],
        )
        .unwrap();
    drop(connection);
    assert_eq!(
        StateStoreError::Corrupt,
        SqliteLicenseStateStore::open_with_audit_keyring(&path, keyring_v1())
            .err()
            .unwrap()
    );
    cleanup(&path);

    let path = temporary_database();
    let mut store = SqliteLicenseStateStore::open_with_audit_keyring(&path, keyring_v1()).unwrap();
    store.compare_and_swap(0, b"state-one").unwrap();
    drop(store);
    assert_eq!(
        StateStoreError::Corrupt,
        SqliteLicenseStateStore::open_with_audit_keyring(&path, keyring_v2_only())
            .err()
            .unwrap()
    );
    cleanup(&path);
}

#[test]
fn audit_key_rotation_migration_and_restore_anchors_are_explicit() {
    let path = temporary_database();
    let mut store = SqliteLicenseStateStore::open_with_audit_keyring(&path, keyring_v1()).unwrap();
    store.compare_and_swap(0, b"state-one").unwrap();
    drop(store);
    let mut rotated =
        SqliteLicenseStateStore::open_with_audit_keyring(&path, keyring_rotated()).unwrap();
    rotated.compare_and_swap(1, b"state-two").unwrap();
    let export = String::from_utf8(rotated.export_audit_log().unwrap()).unwrap();
    assert!(export.contains("audit-key-v1"));
    assert!(export.contains("audit-key-v2"));
    drop(rotated);
    cleanup(&path);

    let path = temporary_database();
    let mut legacy = SqliteLicenseStateStore::open(&path).unwrap();
    legacy.compare_and_swap(0, b"legacy-state").unwrap();
    drop(legacy);
    let migrated = SqliteLicenseStateStore::open_with_audit_keyring(&path, keyring_v1()).unwrap();
    assert!(String::from_utf8(migrated.export_audit_log().unwrap())
        .unwrap()
        .contains("migration-anchor"));
    drop(migrated);
    let connection = Connection::open(&path).unwrap();
    let version: i64 = connection
        .pragma_query_value(None, "user_version", |row| row.get(0))
        .unwrap();
    assert_eq!(2, version);
    connection.pragma_update(None, "user_version", 1).unwrap();
    drop(connection);
    assert_eq!(
        StateStoreError::Input,
        SqliteLicenseStateStore::open(&path).err().unwrap()
    );
    let connection = Connection::open(&path).unwrap();
    connection.pragma_update(None, "user_version", 2).unwrap();
    connection.execute("DROP TABLE license_audit", []).unwrap();
    drop(connection);
    assert_eq!(
        StateStoreError::Corrupt,
        SqliteLicenseStateStore::open_with_audit_keyring(&path, keyring_v1())
            .err()
            .unwrap()
    );
    cleanup(&path);

    let path = temporary_database();
    let mut restored =
        SqliteLicenseStateStore::open_with_audit_keyring(&path, keyring_v1()).unwrap();
    restored
        .restore_empty(&StoredLicenseState::new(17, b"restored".to_vec()).unwrap())
        .unwrap();
    assert!(String::from_utf8(restored.export_audit_log().unwrap())
        .unwrap()
        .contains("restore-anchor"));
    drop(restored);
    cleanup(&path);
}

#[test]
fn audit_keyring_loads_active_and_historical_versions_from_secret_owner() {
    let keys = Keys(BTreeMap::from([
        ("audit-key-v2".to_owned(), vec![0x82; 32]),
        ("audit-key-v1".to_owned(), vec![0x81; 32]),
    ]));
    let keyring =
        load_license_audit_keyring(&keys, "audit-key-v2", &["audit-key-v1".to_owned()]).unwrap();
    assert_eq!("audit-key-v2", keyring.active_key_id());
}

fn keyring_v1() -> LicenseAuditKeyring {
    LicenseAuditKeyring::new(
        LicenseAuditKey::new("audit-key-v1".to_owned(), [0x81; 32]).unwrap(),
        Vec::new(),
    )
    .unwrap()
}

fn keyring_v2_only() -> LicenseAuditKeyring {
    LicenseAuditKeyring::new(
        LicenseAuditKey::new("audit-key-v2".to_owned(), [0x82; 32]).unwrap(),
        Vec::new(),
    )
    .unwrap()
}

fn keyring_rotated() -> LicenseAuditKeyring {
    LicenseAuditKeyring::new(
        LicenseAuditKey::new("audit-key-v2".to_owned(), [0x82; 32]).unwrap(),
        vec![LicenseAuditKey::new("audit-key-v1".to_owned(), [0x81; 32]).unwrap()],
    )
    .unwrap()
}

fn temporary_database() -> PathBuf {
    std::env::temp_dir().join(format!(
        "superconnect-license-audit-{}-{}.sqlite3",
        std::process::id(),
        TEMP_COUNTER.fetch_add(1, Ordering::Relaxed),
    ))
}

fn cleanup(path: &Path) {
    for suffix in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{}{suffix}", path.display()));
    }
}
