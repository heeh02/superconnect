use p256::ecdsa::signature::Signer as _;
use p256::ecdsa::{Signature, SigningKey};
use sha2::{Digest, Sha256};
use std::cell::Cell;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use superconnect_license_service_domain::{
    device_proof_message, AccountSubject, ApplyError, AuthenticatedAccount, ChallengeMaterial,
    DeviceChallengeRequest, DeviceProofRequest, DurableLicenseApplication, DurableLicenseError,
    EventDisposition, IssueError, LicenseApiError, LicenseApplication, LicenseIssuer,
    LicenseStateStore, Offer, ProofError, SqliteLicenseStateStore, StateStoreError,
    StoredLicenseState, VerifiedStoreEvent,
};

mod support;

const NOW: u64 = 2_000_000_000;
const AUDIENCE: &str = "com.superconnect.mac";
const ISSUER: &str = "https://license.superconnect.test";

fn account(value: &str) -> AccountSubject {
    AccountSubject::parse(value).unwrap()
}

fn principal(value: &str) -> AuthenticatedAccount {
    AuthenticatedAccount::from_verified_subject(account(value), NOW)
}

fn application() -> LicenseApplication {
    application_for(AUDIENCE)
}

fn application_for(audience: &str) -> LicenseApplication {
    LicenseApplication::new(
        LicenseIssuer::from_private_scalar(ISSUER, "test-key-1", [8; 32]).unwrap(),
        [audience.to_owned()],
        120,
    )
    .unwrap()
}

fn event(owner: &str, transaction: &str, sequence: u64) -> VerifiedStoreEvent {
    support::verified_event(
        &account(owner),
        transaction,
        Offer::Supporter6,
        EventDisposition::Active,
        sequence,
        NOW + sequence,
        sequence as u8,
    )
}

fn challenge_request(operation: &str) -> DeviceChallengeRequest {
    DeviceChallengeRequest::decode(
        format!(r#"{{"operation":"{operation}","audience":"{AUDIENCE}"}}"#).as_bytes(),
    )
    .unwrap()
}

fn proof_request(
    challenge: &superconnect_license_service_domain::DeviceChallengeResponse,
    key: &SigningKey,
) -> DeviceProofRequest {
    let public = key.verifying_key().to_encoded_point(false);
    let message = device_proof_message(challenge.challenge(), public.as_bytes()).unwrap();
    let signature: Signature = key.sign(&message);
    DeviceProofRequest::from_submission(
        challenge.challenge().id.clone(),
        public.as_bytes().to_vec(),
        signature.to_der().as_bytes().to_vec(),
    )
    .unwrap()
}

#[test]
fn sqlite_restart_restores_ledger_device_and_consumed_challenge() {
    let path = temporary_database("restart");
    let owner = principal("account-restart");
    let key = SigningKey::from_bytes((&[7_u8; 32]).into()).unwrap();
    let enrollment_proof;
    let thumbprint;
    {
        let store = SqliteLicenseStateStore::open(&path).unwrap();
        let mut durable = DurableLicenseApplication::open(application(), store).unwrap();
        durable
            .apply_verified_store_event(event("account-restart", "checkout-restart", 1))
            .unwrap();
        let challenge = durable
            .begin_device_proof(
                &owner,
                challenge_request("enroll"),
                ChallengeMaterial::new("enroll-restart", [0x11; 32]).unwrap(),
                NOW + 2,
            )
            .unwrap();
        enrollment_proof = proof_request(&challenge, &key);
        let enrollment = durable
            .enroll_device(&owner, enrollment_proof.clone(), NOW + 3)
            .unwrap();
        thumbprint = *enrollment.device_thumbprint();
        assert_eq!(durable.revision(), 3);
    }

    let store = SqliteLicenseStateStore::open(&path).unwrap();
    let mut restored = DurableLicenseApplication::open(application(), store).unwrap();
    assert_eq!(restored.revision(), 3);
    assert_eq!(
        restored
            .enroll_device(&owner, enrollment_proof, NOW + 4)
            .unwrap_err(),
        DurableLicenseError::Application(LicenseApiError::Proof(ProofError::ChallengeMissing))
    );
    let refresh = restored
        .begin_device_proof(
            &owner,
            challenge_request("refresh"),
            ChallengeMaterial::new("refresh-restart", [0x22; 32]).unwrap(),
            NOW + 5,
        )
        .unwrap();
    let grant = restored
        .refresh_grant(
            &owner,
            proof_request(&refresh, &key),
            NOW + 6,
            "grant-restart",
        )
        .unwrap();
    assert!(!grant.token().is_empty());
    assert_eq!(
        <[u8; 32]>::from(Sha256::digest(
            key.verifying_key().to_encoded_point(false).as_bytes()
        )),
        thumbprint
    );
    cleanup_database(&path);
}

#[test]
fn account_deletion_persists_and_restore_requires_fresh_device_binding() {
    let path = temporary_database("account-deletion");
    let owner = principal("account-deletion");
    let key = SigningKey::from_bytes((&[7_u8; 32]).into()).unwrap();
    {
        let store = SqliteLicenseStateStore::open(&path).unwrap();
        let mut durable = DurableLicenseApplication::open(application(), store).unwrap();
        durable
            .apply_verified_store_event(event("account-deletion", "checkout-deletion", 1))
            .unwrap();
        let enrollment = durable
            .begin_device_proof(
                &owner,
                challenge_request("enroll"),
                ChallengeMaterial::new("enroll-before-deletion", [0x61; 32]).unwrap(),
                NOW + 2,
            )
            .unwrap();
        durable
            .enroll_device(&owner, proof_request(&enrollment, &key), NOW + 3)
            .unwrap();
        assert!(durable.delete_account(&owner).unwrap());
        assert_eq!(durable.revision(), 4);
    }

    let store = SqliteLicenseStateStore::open(&path).unwrap();
    let mut restored = DurableLicenseApplication::open(application(), store).unwrap();
    assert_eq!(restored.revision(), 4);
    assert!(!restored.delete_account(&owner).unwrap());
    assert_eq!(restored.revision(), 4);
    let denied = restored
        .begin_device_proof(
            &owner,
            challenge_request("refresh"),
            ChallengeMaterial::new("refresh-after-deletion", [0x62; 32]).unwrap(),
            NOW + 4,
        )
        .unwrap();
    assert_eq!(
        restored
            .refresh_grant(
                &owner,
                proof_request(&denied, &key),
                NOW + 5,
                "grant-after-deletion",
            )
            .unwrap_err(),
        DurableLicenseError::Application(LicenseApiError::Proof(ProofError::Issue(
            IssueError::Domain(ApplyError::AccountDeleted),
        )))
    );

    let restore = restored
        .apply_verified_store_event_for_restore(
            &AuthenticatedAccount::from_verified_subject(account("account-deletion"), NOW + 1),
            event("account-deletion", "checkout-deletion", 1),
        )
        .unwrap();
    assert!(restore.effective_grant.is_some());
    let enrollment = restored
        .begin_device_proof(
            &owner,
            challenge_request("enroll"),
            ChallengeMaterial::new("enroll-after-restore", [0x63; 32]).unwrap(),
            NOW + 6,
        )
        .unwrap();
    restored
        .enroll_device(&owner, proof_request(&enrollment, &key), NOW + 7)
        .unwrap();
    let refresh = restored
        .begin_device_proof(
            &owner,
            challenge_request("refresh"),
            ChallengeMaterial::new("refresh-after-restore", [0x64; 32]).unwrap(),
            NOW + 8,
        )
        .unwrap();
    assert!(!restored
        .refresh_grant(
            &owner,
            proof_request(&refresh, &key),
            NOW + 9,
            "grant-after-restore",
        )
        .unwrap()
        .token()
        .is_empty());
    cleanup_database(&path);
}

#[test]
fn persistence_failure_rolls_back_domain_and_challenge_mutations() {
    let fail_next = Rc::new(Cell::new(true));
    let store = FailOnceStore {
        state: None,
        fail_next: fail_next.clone(),
    };
    let mut durable = DurableLicenseApplication::open(application(), store).unwrap();
    assert_eq!(
        durable
            .apply_verified_store_event(event("account-rollback", "checkout-rollback", 1))
            .unwrap_err(),
        DurableLicenseError::Store(StateStoreError::Unavailable)
    );
    let retry = durable
        .apply_verified_store_event(event("account-rollback", "checkout-rollback", 1))
        .unwrap();
    assert!(retry.changed);

    fail_next.set(true);
    let owner = principal("account-rollback");
    let material = ChallengeMaterial::new("challenge-rollback", [0x33; 32]).unwrap();
    assert_eq!(
        durable
            .begin_device_proof(
                &owner,
                challenge_request("enroll"),
                material.clone(),
                NOW + 2,
            )
            .unwrap_err(),
        DurableLicenseError::Store(StateStoreError::Unavailable)
    );
    let challenge = durable
        .begin_device_proof(&owner, challenge_request("enroll"), material, NOW + 2)
        .unwrap();
    let key = SigningKey::from_bytes((&[7_u8; 32]).into()).unwrap();
    let valid = proof_request(&challenge, &key);
    let invalid = DeviceProofRequest::from_submission(
        challenge.challenge().id.clone(),
        key.verifying_key()
            .to_encoded_point(false)
            .as_bytes()
            .to_vec(),
        vec![0x30, 0x00],
    )
    .unwrap();
    fail_next.set(true);
    assert_eq!(
        durable.enroll_device(&owner, invalid, NOW + 3).unwrap_err(),
        DurableLicenseError::Store(StateStoreError::Unavailable)
    );
    assert!(durable.enroll_device(&owner, valid, NOW + 3).is_ok());
}

#[test]
fn sqlite_compare_and_swap_prevents_lost_updates() {
    let path = temporary_database("cas");
    let first_store = SqliteLicenseStateStore::open(&path).unwrap();
    let second_store = SqliteLicenseStateStore::open(&path).unwrap();
    let mut first = DurableLicenseApplication::open(application(), first_store).unwrap();
    let mut stale = DurableLicenseApplication::open(application(), second_store).unwrap();
    first
        .apply_verified_store_event(event("account-a", "checkout-a", 1))
        .unwrap();
    assert_eq!(
        stale
            .apply_verified_store_event(event("account-b", "checkout-b", 1))
            .unwrap_err(),
        DurableLicenseError::Store(StateStoreError::Conflict)
    );
    let store = SqliteLicenseStateStore::open(&path).unwrap();
    let mut restored = DurableLicenseApplication::open(application(), store).unwrap();
    assert_eq!(restored.revision(), 1);
    assert!(restored
        .apply_verified_store_event(event("account-b", "checkout-b", 1))
        .is_ok());
    cleanup_database(&path);
}

#[test]
fn matching_bad_signature_consumes_challenge_durably() {
    let path = temporary_database("bad-signature");
    let owner = principal("account-bad-signature");
    let key = SigningKey::from_bytes((&[7_u8; 32]).into()).unwrap();
    let valid_proof;
    {
        let store = SqliteLicenseStateStore::open(&path).unwrap();
        let mut durable = DurableLicenseApplication::open(application(), store).unwrap();
        durable
            .apply_verified_store_event(event("account-bad-signature", "checkout-bad-signature", 1))
            .unwrap();
        let challenge = durable
            .begin_device_proof(
                &owner,
                challenge_request("enroll"),
                ChallengeMaterial::new("enroll-bad-signature", [0x44; 32]).unwrap(),
                NOW + 2,
            )
            .unwrap();
        valid_proof = proof_request(&challenge, &key);
        let invalid = DeviceProofRequest::from_submission(
            challenge.challenge().id.clone(),
            key.verifying_key()
                .to_encoded_point(false)
                .as_bytes()
                .to_vec(),
            vec![0x30, 0x00],
        )
        .unwrap();
        assert_eq!(
            durable.enroll_device(&owner, invalid, NOW + 3).unwrap_err(),
            DurableLicenseError::Application(LicenseApiError::Proof(ProofError::Signature))
        );
        assert_eq!(durable.revision(), 3);
    }
    let store = SqliteLicenseStateStore::open(&path).unwrap();
    let mut restored = DurableLicenseApplication::open(application(), store).unwrap();
    assert_eq!(
        restored
            .enroll_device(&owner, valid_proof, NOW + 4)
            .unwrap_err(),
        DurableLicenseError::Application(LicenseApiError::Proof(ProofError::ChallengeMissing))
    );
    cleanup_database(&path);
}

#[test]
fn allowlist_change_drops_pending_challenge_and_persists_normalized_state() {
    let path = temporary_database("allowlist-change");
    let owner = principal("account-allowlist");
    let key = SigningKey::from_bytes((&[7_u8; 32]).into()).unwrap();
    let proof;
    {
        let store = SqliteLicenseStateStore::open(&path).unwrap();
        let mut durable = DurableLicenseApplication::open(application(), store).unwrap();
        durable
            .apply_verified_store_event(event("account-allowlist", "checkout-allowlist", 1))
            .unwrap();
        let challenge = durable
            .begin_device_proof(
                &owner,
                challenge_request("enroll"),
                ChallengeMaterial::new("enroll-allowlist", [0x55; 32]).unwrap(),
                NOW + 2,
            )
            .unwrap();
        proof = proof_request(&challenge, &key);
        assert_eq!(durable.revision(), 2);
    }
    {
        let store = SqliteLicenseStateStore::open(&path).unwrap();
        let migrated =
            DurableLicenseApplication::open(application_for("com.superconnect.ipados"), store)
                .unwrap();
        assert_eq!(migrated.revision(), 3);
    }
    let store = SqliteLicenseStateStore::open(&path).unwrap();
    let mut restored = DurableLicenseApplication::open(application(), store).unwrap();
    assert_eq!(restored.revision(), 3);
    assert_eq!(
        restored.enroll_device(&owner, proof, NOW + 3).unwrap_err(),
        DurableLicenseError::Application(LicenseApiError::Proof(ProofError::ChallengeMissing))
    );
    cleanup_database(&path);
}

#[test]
fn sqlite_state_checksum_detects_corruption_before_restore() {
    let path = temporary_database("corrupt");
    {
        let store = SqliteLicenseStateStore::open(&path).unwrap();
        let mut durable = DurableLicenseApplication::open(application(), store).unwrap();
        durable
            .apply_verified_store_event(event("account-corrupt", "checkout-corrupt", 1))
            .unwrap();
    }
    let connection = rusqlite::Connection::open(&path).unwrap();
    connection
        .execute(
            "UPDATE license_state SET state = X'00' WHERE singleton = 1",
            [],
        )
        .unwrap();
    drop(connection);
    let store = SqliteLicenseStateStore::open(&path).unwrap();
    match DurableLicenseApplication::open(application(), store) {
        Err(error) => assert_eq!(error, DurableLicenseError::Store(StateStoreError::Corrupt)),
        Ok(_) => panic!("tampered state must not restore"),
    }
    cleanup_database(&path);
}

#[cfg(unix)]
#[test]
fn sqlite_file_requires_owner_only_permissions_and_rejects_symlinks() {
    use std::os::unix::fs::{symlink, PermissionsExt};

    let path = temporary_database("permissions");
    let store = SqliteLicenseStateStore::open(&path).unwrap();
    drop(store);
    let mode = std::fs::metadata(&path).unwrap().permissions().mode();
    assert_eq!(mode & 0o077, 0);

    let permissive = temporary_database("permissive");
    std::fs::write(&permissive, []).unwrap();
    let mut permissions = std::fs::metadata(&permissive).unwrap().permissions();
    permissions.set_mode(0o644);
    std::fs::set_permissions(&permissive, permissions).unwrap();
    assert!(matches!(
        SqliteLicenseStateStore::open(&permissive),
        Err(StateStoreError::Input)
    ));

    let link = temporary_database("symlink");
    symlink(&path, &link).unwrap();
    assert!(matches!(
        SqliteLicenseStateStore::open(&link),
        Err(StateStoreError::Input)
    ));
    cleanup_database(&link);
    cleanup_database(&permissive);
    cleanup_database(&path);
}

struct FailOnceStore {
    state: Option<StoredLicenseState>,
    fail_next: Rc<Cell<bool>>,
}

impl LicenseStateStore for FailOnceStore {
    fn load(&mut self) -> Result<Option<StoredLicenseState>, StateStoreError> {
        Ok(self.state.clone())
    }

    fn compare_and_swap(
        &mut self,
        expected_revision: u64,
        state: &[u8],
    ) -> Result<u64, StateStoreError> {
        if self.fail_next.replace(false) {
            return Err(StateStoreError::Unavailable);
        }
        let actual = self.state.as_ref().map_or(0, StoredLicenseState::revision);
        if actual != expected_revision {
            return Err(StateStoreError::Conflict);
        }
        let revision = expected_revision + 1;
        self.state = Some(StoredLicenseState::new(revision, state.to_vec()).unwrap());
        Ok(revision)
    }
}

fn temporary_database(label: &str) -> PathBuf {
    let unique = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    std::env::temp_dir().join(format!(
        "superconnect-license-{label}-{}-{unique}.sqlite3",
        std::process::id(),
    ))
}

fn cleanup_database(path: &Path) {
    for suffix in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{}{suffix}", path.display()));
    }
}
