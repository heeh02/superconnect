use p256::ecdsa::signature::{Signer as _, Verifier as _};
use p256::ecdsa::{Signature, SigningKey};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use superconnect_commercial::{verify, Grant, VerifyInput};
use superconnect_license_service_domain::{
    device_proof_message, AccountSubject, BeginDeviceProofChallenge, DeviceGrantExchange,
    DeviceProofOperation, DeviceProofSubmission, EventDisposition, LicenseIssuer, LicenseLedger,
    Offer, ProofError,
};

mod support;

const NOW: u64 = 2_000_000_000;
const ISSUER: &str = "https://license.superconnect.test";
const AUDIENCE: &str = "com.superconnect.mac";

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ProofVector {
    contract: String,
    operation: String,
    audience: String,
    challenge_id: String,
    nonce_hex: String,
    expires_at_unix_seconds: u64,
    #[serde(rename = "publicKeySEC1Hex")]
    public_key_sec1_hex: String,
    device_key_thumbprint_hex: String,
    message_hex: String,
    #[serde(rename = "signatureDERHex")]
    signature_der_hex: String,
}

fn account(value: &str) -> AccountSubject {
    AccountSubject::parse(value).unwrap()
}

fn active_ledger(owner: &AccountSubject) -> LicenseLedger {
    let mut ledger = LicenseLedger::default();
    ledger
        .apply_store_event(support::verified_event(
            owner,
            "checkout-1",
            Offer::Supporter6,
            EventDisposition::Active,
            1,
            NOW,
            0x33,
        ))
        .unwrap();
    ledger
}

fn exchange() -> DeviceGrantExchange {
    DeviceGrantExchange::new([AUDIENCE.to_owned()]).unwrap()
}

fn submission(
    challenge: &superconnect_license_service_domain::DeviceProofChallenge,
    signing_key: &SigningKey,
) -> DeviceProofSubmission {
    let public = signing_key.verifying_key().to_encoded_point(false);
    let message = device_proof_message(challenge, public.as_bytes()).unwrap();
    let signature: Signature = signing_key.sign(&message);
    DeviceProofSubmission {
        challenge_id: challenge.id.clone(),
        public_key_sec1: public.as_bytes().to_vec(),
        signature_der: signature.to_der().as_bytes().to_vec(),
    }
}

#[test]
fn enrollment_and_refresh_require_one_time_device_proofs() {
    let owner = account("account-1");
    let mut ledger = active_ledger(&owner);
    let signing_key = SigningKey::from_bytes((&[7u8; 32]).into()).unwrap();
    let issuer = LicenseIssuer::from_private_scalar(ISSUER, "test-key-1", [8; 32]).unwrap();
    let mut exchange = exchange();

    let enrollment = exchange
        .begin(BeginDeviceProofChallenge {
            account: owner.clone(),
            operation: DeviceProofOperation::Enroll,
            audience: AUDIENCE.to_owned(),
            challenge_id: "enroll-1".to_owned(),
            nonce: [0x11; 32],
            now_unix_seconds: NOW,
            expires_at_unix_seconds: NOW + 120,
        })
        .unwrap();
    let enrollment_submission = submission(&enrollment, &signing_key);
    let (thumbprint, changed) = exchange
        .enroll(&mut ledger, &owner, enrollment_submission.clone(), NOW + 1)
        .unwrap();
    assert!(changed);
    assert_eq!(
        thumbprint.0,
        <[u8; 32]>::from(Sha256::digest(
            signing_key
                .verifying_key()
                .to_encoded_point(false)
                .as_bytes()
        ))
    );
    assert_eq!(
        exchange
            .enroll(&mut ledger, &owner, enrollment_submission, NOW + 2)
            .unwrap_err(),
        ProofError::ChallengeMissing
    );

    let refresh = exchange
        .begin(BeginDeviceProofChallenge {
            account: owner.clone(),
            operation: DeviceProofOperation::Refresh,
            audience: AUDIENCE.to_owned(),
            challenge_id: "refresh-1".to_owned(),
            nonce: [0x22; 32],
            now_unix_seconds: NOW + 2,
            expires_at_unix_seconds: NOW + 122,
        })
        .unwrap();
    let envelope = exchange
        .refresh(
            &ledger,
            &issuer,
            &owner,
            submission(&refresh, &signing_key),
            NOW + 3,
            "grant-1",
        )
        .unwrap();
    let public = issuer.public_key_sec1();
    let verified = verify(VerifyInput {
        token: envelope.token.as_bytes(),
        public_key_sec1: &public,
        expected_issuer: ISSUER,
        expected_audience: AUDIENCE,
        device_key_thumbprint: &thumbprint.0,
        wall_clock_unix_seconds: envelope.authenticated_server_time_unix_seconds,
        last_trusted_server_unix_seconds: envelope.authenticated_server_time_unix_seconds,
    })
    .unwrap();
    assert_eq!(verified.grant, Grant::Supporter);
}

#[test]
fn account_operation_expiry_and_signature_fail_closed() {
    let owner = account("account-1");
    let other = account("account-2");
    let mut ledger = active_ledger(&owner);
    let signing_key = SigningKey::from_bytes((&[7u8; 32]).into()).unwrap();
    assert_eq!(
        DeviceGrantExchange::new(Vec::<String>::new()).err(),
        Some(ProofError::Audience)
    );
    let mut exchange = exchange();
    assert_eq!(
        exchange
            .begin(BeginDeviceProofChallenge {
                account: owner.clone(),
                operation: DeviceProofOperation::Enroll,
                audience: "com.example.unlisted".to_owned(),
                challenge_id: "unlisted-1".to_owned(),
                nonce: [0x33; 32],
                now_unix_seconds: NOW,
                expires_at_unix_seconds: NOW + 10,
            })
            .unwrap_err(),
        ProofError::Audience
    );
    let challenge = exchange
        .begin(BeginDeviceProofChallenge {
            account: owner.clone(),
            operation: DeviceProofOperation::Enroll,
            audience: AUDIENCE.to_owned(),
            challenge_id: "enroll-1".to_owned(),
            nonce: [0x11; 32],
            now_unix_seconds: NOW,
            expires_at_unix_seconds: NOW + 10,
        })
        .unwrap();
    let proof = submission(&challenge, &signing_key);
    assert_eq!(
        exchange
            .enroll(&mut ledger, &other, proof.clone(), NOW + 1)
            .unwrap_err(),
        ProofError::AccountMismatch
    );
    let issuer = LicenseIssuer::from_private_scalar(ISSUER, "test-key-1", [8; 32]).unwrap();
    assert_eq!(
        exchange
            .refresh(&ledger, &issuer, &owner, proof.clone(), NOW + 1, "grant-1")
            .unwrap_err(),
        ProofError::OperationMismatch
    );
    let mut tampered = proof;
    tampered.signature_der[0] ^= 1;
    assert_eq!(
        exchange
            .enroll(&mut ledger, &owner, tampered, NOW + 1)
            .unwrap_err(),
        ProofError::Signature
    );

    let expired = exchange
        .begin(BeginDeviceProofChallenge {
            account: owner.clone(),
            operation: DeviceProofOperation::Enroll,
            audience: AUDIENCE.to_owned(),
            challenge_id: "enroll-2".to_owned(),
            nonce: [0x22; 32],
            now_unix_seconds: NOW,
            expires_at_unix_seconds: NOW + 10,
        })
        .unwrap();
    assert_eq!(
        exchange
            .enroll(
                &mut ledger,
                &owner,
                submission(&expired, &signing_key),
                NOW + 11,
            )
            .unwrap_err(),
        ProofError::Expired
    );
}

#[test]
fn revoked_purchase_cannot_refresh_a_device_grant() {
    let owner = account("account-1");
    let mut ledger = active_ledger(&owner);
    let signing_key = SigningKey::from_bytes((&[7u8; 32]).into()).unwrap();
    let issuer = LicenseIssuer::from_private_scalar(ISSUER, "test-key-1", [8; 32]).unwrap();
    let mut exchange = exchange();
    let enroll = exchange
        .begin(BeginDeviceProofChallenge {
            account: owner.clone(),
            operation: DeviceProofOperation::Enroll,
            audience: AUDIENCE.to_owned(),
            challenge_id: "enroll-1".to_owned(),
            nonce: [0x11; 32],
            now_unix_seconds: NOW,
            expires_at_unix_seconds: NOW + 120,
        })
        .unwrap();
    exchange
        .enroll(
            &mut ledger,
            &owner,
            submission(&enroll, &signing_key),
            NOW + 1,
        )
        .unwrap();
    ledger
        .apply_store_event(support::verified_event(
            &owner,
            "checkout-1",
            Offer::Supporter6,
            EventDisposition::Revoked,
            2,
            NOW + 2,
            0x44,
        ))
        .unwrap();
    let refresh = exchange
        .begin(BeginDeviceProofChallenge {
            account: owner.clone(),
            operation: DeviceProofOperation::Refresh,
            audience: AUDIENCE.to_owned(),
            challenge_id: "refresh-1".to_owned(),
            nonce: [0x22; 32],
            now_unix_seconds: NOW + 2,
            expires_at_unix_seconds: NOW + 122,
        })
        .unwrap();
    assert_eq!(
        exchange
            .refresh(
                &ledger,
                &issuer,
                &owner,
                submission(&refresh, &signing_key),
                NOW + 3,
                "grant-1",
            )
            .unwrap_err(),
        ProofError::Issue(superconnect_license_service_domain::IssueError::Domain(
            superconnect_license_service_domain::ApplyError::NoActiveGrant,
        ))
    );
}

#[test]
fn canonical_device_proof_vector_matches_message_signature_and_thumbprint() {
    let vector: ProofVector = serde_json::from_slice(include_bytes!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../commercial/test-vectors/sc-device-proof-v1.json"
    )))
    .unwrap();
    assert_eq!(vector.contract, "SC-DEVICE-PROOF-v1");
    assert_eq!(vector.operation, "refresh");
    let nonce: [u8; 32] = decode_hex(&vector.nonce_hex).try_into().unwrap();
    let public_key = decode_hex(&vector.public_key_sec1_hex);
    let challenge = superconnect_license_service_domain::DeviceProofChallenge {
        id: vector.challenge_id,
        operation: DeviceProofOperation::Refresh,
        audience: vector.audience,
        nonce,
        expires_at_unix_seconds: vector.expires_at_unix_seconds,
    };
    let message = device_proof_message(&challenge, &public_key).unwrap();
    assert_eq!(message, decode_hex(&vector.message_hex));
    assert_eq!(
        <[u8; 32]>::from(Sha256::digest(&public_key)),
        <[u8; 32]>::try_from(decode_hex(&vector.device_key_thumbprint_hex)).unwrap()
    );
    let verifying_key = p256::ecdsa::VerifyingKey::from_sec1_bytes(&public_key).unwrap();
    let signature = Signature::from_der(&decode_hex(&vector.signature_der_hex)).unwrap();
    verifying_key.verify(&message, &signature).unwrap();
}

fn decode_hex(value: &str) -> Vec<u8> {
    assert!(value.len().is_multiple_of(2));
    value
        .as_bytes()
        .chunks_exact(2)
        .map(|pair| {
            let text = std::str::from_utf8(pair).unwrap();
            u8::from_str_radix(text, 16).unwrap()
        })
        .collect()
}
