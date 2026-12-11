use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use superconnect_license_service_domain::{
    load_license_backup_keyring, open_license_state_backup, seal_license_state_backup,
    LicenseBackupEntropyError, LicenseBackupError, LicenseBackupKey, LicenseBackupKeyring,
    LicenseBackupNonceGenerator, LicenseBackupSecretError, LicenseBackupSecretProvider,
    LicenseStateStore, SqliteLicenseStateStore, StateStoreError, StoredLicenseState,
};
use zeroize::Zeroizing;

const NOW: u64 = 2_000_000_000;
static TEMP_COUNTER: AtomicU64 = AtomicU64::new(1);

struct Nonce([u8; 12]);

struct Keys(BTreeMap<String, Vec<u8>>);

impl LicenseBackupSecretProvider for Keys {
    fn load_backup_key(
        &self,
        key_id: &str,
    ) -> Result<Zeroizing<Vec<u8>>, LicenseBackupSecretError> {
        self.0
            .get(key_id)
            .cloned()
            .map(Zeroizing::new)
            .ok_or(LicenseBackupSecretError::Rejected)
    }
}

impl LicenseBackupNonceGenerator for Nonce {
    fn fill_nonce(&mut self, destination: &mut [u8; 12]) -> Result<(), LicenseBackupEntropyError> {
        *destination = self.0;
        Ok(())
    }
}

#[test]
fn encrypted_backup_round_trips_revision_without_plaintext_leakage() {
    let state = StoredLicenseState::new(7, b"sensitive-account-state".to_vec()).unwrap();
    let keyring = keyring("backup-key-v1", [0x31; 32], Vec::new());
    let backup = seal_license_state_backup(&state, NOW, &keyring, &mut Nonce([0x41; 12])).unwrap();
    assert!(!backup
        .windows(state.state().len())
        .any(|window| window == state.state()));
    let opened = open_license_state_backup(&backup, &keyring).unwrap();
    assert_eq!(NOW, opened.created_at_unix_seconds());
    assert_eq!("backup-key-v1", opened.key_id());
    assert_eq!(7, opened.state().revision());
    assert_eq!(state.state(), opened.state().state());
}

#[test]
fn historical_key_rotation_tamper_wrong_key_and_nonce_failure_are_closed() {
    let state = StoredLicenseState::new(9, b"state-for-rotation".to_vec()).unwrap();
    let original = LicenseBackupKey::new("backup-key-v1".to_owned(), [0x51; 32]).unwrap();
    let backup = seal_license_state_backup(
        &state,
        NOW,
        &LicenseBackupKeyring::new(original.clone(), Vec::new()).unwrap(),
        &mut Nonce([0x61; 12]),
    )
    .unwrap();
    let rotated = LicenseBackupKeyring::new(
        LicenseBackupKey::new("backup-key-v2".to_owned(), [0x52; 32]).unwrap(),
        vec![original],
    )
    .unwrap();
    assert_eq!(
        9,
        open_license_state_backup(&backup, &rotated)
            .unwrap()
            .state()
            .revision()
    );
    let wrong = keyring("backup-key-v2", [0x52; 32], Vec::new());
    assert_eq!(
        LicenseBackupError::KeyUnavailable,
        open_license_state_backup(&backup, &wrong).unwrap_err()
    );
    let wrong_material = keyring("backup-key-v1", [0x99; 32], Vec::new());
    assert_eq!(
        LicenseBackupError::Corrupt,
        open_license_state_backup(&backup, &wrong_material).unwrap_err()
    );
    let mut tampered = backup.clone();
    let last = tampered.len() - 1;
    tampered[last] ^= 1;
    assert_eq!(
        LicenseBackupError::Corrupt,
        open_license_state_backup(&tampered, &rotated).unwrap_err()
    );
    assert_eq!(
        LicenseBackupError::Unavailable,
        seal_license_state_backup(&state, NOW, &rotated, &mut Nonce([0; 12])).unwrap_err()
    );
}

#[test]
fn keyring_loads_active_and_historical_versions_from_secret_owner() {
    let keys = Keys(BTreeMap::from([
        ("backup-key-v2".to_owned(), vec![0x72; 32]),
        ("backup-key-v1".to_owned(), vec![0x71; 32]),
    ]));
    let keyring =
        load_license_backup_keyring(&keys, "backup-key-v2", &["backup-key-v1".to_owned()]).unwrap();
    assert_eq!("backup-key-v2", keyring.active_key_id());
}

#[test]
fn sqlite_restore_requires_empty_store_preserves_revision_and_resumes_cas() {
    let path = temporary_database();
    let mut store = SqliteLicenseStateStore::open(&path).unwrap();
    let restored = StoredLicenseState::new(17, b"restored-state".to_vec()).unwrap();
    store.restore_empty(&restored).unwrap();
    let loaded = store.load().unwrap().unwrap();
    assert_eq!(17, loaded.revision());
    assert_eq!(restored.state(), loaded.state());
    assert_eq!(
        StateStoreError::Conflict,
        store.restore_empty(&restored).unwrap_err()
    );
    assert_eq!(
        18,
        store.compare_and_swap(17, b"post-restore-state").unwrap()
    );
    assert_eq!(18, store.load().unwrap().unwrap().revision());
    drop(store);
    cleanup(&path);
}

fn keyring(id: &str, bytes: [u8; 32], historical: Vec<LicenseBackupKey>) -> LicenseBackupKeyring {
    LicenseBackupKeyring::new(
        LicenseBackupKey::new(id.to_owned(), bytes).unwrap(),
        historical,
    )
    .unwrap()
}

fn temporary_database() -> PathBuf {
    std::env::temp_dir().join(format!(
        "superconnect-license-backup-{}-{}.sqlite3",
        std::process::id(),
        TEMP_COUNTER.fetch_add(1, Ordering::Relaxed),
    ))
}

fn cleanup(path: &Path) {
    for suffix in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{}{suffix}", path.display()));
    }
}
