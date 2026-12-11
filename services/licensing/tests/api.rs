use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use p256::ecdsa::signature::Signer as _;
use p256::ecdsa::{Signature, SigningKey};
use superconnect_commercial::{verify, Grant, VerifyInput};
use superconnect_license_service_domain::{
    device_proof_message, AccountSubject, AuthenticatedAccount, ChallengeMaterial,
    DeviceChallengeRequest, DeviceProofRequest, EventDisposition, LicenseApplication,
    LicenseIssuer, Offer, VerifiedStoreEvent,
};

mod support;

const NOW: u64 = 2_000_000_000;
const AUDIENCE: &str = "com.superconnect.mac";
const ISSUER: &str = "https://license.superconnect.test";

fn account(value: &str) -> AccountSubject {
    AccountSubject::parse(value).unwrap()
}

fn event(
    owner: &AccountSubject,
    disposition: EventDisposition,
    sequence: u64,
) -> VerifiedStoreEvent {
    support::verified_event(
        owner,
        "checkout-1",
        Offer::Supporter6,
        disposition,
        sequence,
        NOW + sequence,
        sequence as u8,
    )
}

fn application() -> LicenseApplication {
    let issuer = LicenseIssuer::from_private_scalar(ISSUER, "test-key-1", [8; 32]).unwrap();
    LicenseApplication::new(issuer, [AUDIENCE.to_owned()], 120).unwrap()
}

fn proof_request(
    challenge: &superconnect_license_service_domain::DeviceChallengeResponse,
    signing_key: &SigningKey,
) -> DeviceProofRequest {
    let public = signing_key.verifying_key().to_encoded_point(false);
    let message = device_proof_message(challenge.challenge(), public.as_bytes()).unwrap();
    let signature: Signature = signing_key.sign(&message);
    let json = serde_json::json!({
        "challengeId": challenge.challenge().id,
        "publicKeySEC1Base64URL": URL_SAFE_NO_PAD.encode(public.as_bytes()),
        "signatureDERBase64URL": URL_SAFE_NO_PAD.encode(signature.to_der().as_bytes()),
    });
    DeviceProofRequest::decode(&serde_json::to_vec(&json).unwrap()).unwrap()
}

#[test]
fn authenticated_account_enrolls_and_refreshes_without_account_in_request_body() {
    let owner = account("account-1");
    let principal = AuthenticatedAccount::from_verified_subject(owner.clone(), 1);
    let signing_key = SigningKey::from_bytes((&[7u8; 32]).into()).unwrap();
    let mut app = application();
    app.apply_verified_store_event(event(&owner, EventDisposition::Active, 1))
        .unwrap();

    let enroll_request = DeviceChallengeRequest::decode(
        br#"{"operation":"enroll","audience":"com.superconnect.mac"}"#,
    )
    .unwrap();
    let enroll_challenge = app
        .begin_device_proof(
            &principal,
            enroll_request,
            ChallengeMaterial::new("enroll-1", [0x11; 32]).unwrap(),
            NOW + 2,
        )
        .unwrap();
    let challenge_json: serde_json::Value =
        serde_json::from_slice(&enroll_challenge.encode_json().unwrap()).unwrap();
    assert_eq!(challenge_json["contract"], "SC-LICENSE-HTTP-v1");
    assert!(challenge_json.get("account").is_none());
    let enrollment = app
        .enroll_device(
            &principal,
            proof_request(&enroll_challenge, &signing_key),
            NOW + 3,
        )
        .unwrap();
    assert!(enrollment.changed());
    let enrollment_json: serde_json::Value =
        serde_json::from_slice(&enrollment.encode_json().unwrap()).unwrap();
    assert_eq!(enrollment_json["contract"], "SC-LICENSE-HTTP-v1");

    let refresh_request = DeviceChallengeRequest::decode(
        br#"{"operation":"refresh","audience":"com.superconnect.mac"}"#,
    )
    .unwrap();
    let refresh_challenge = app
        .begin_device_proof(
            &principal,
            refresh_request,
            ChallengeMaterial::new("refresh-1", [0x22; 32]).unwrap(),
            NOW + 4,
        )
        .unwrap();
    let grant = app
        .refresh_grant(
            &principal,
            proof_request(&refresh_challenge, &signing_key),
            NOW + 5,
            "grant-1",
        )
        .unwrap();
    let public = app.verification_key_sec1();
    let grant_json: serde_json::Value =
        serde_json::from_slice(&grant.encode_json().unwrap()).unwrap();
    assert_eq!(grant_json["contract"], "SC-LICENSE-HTTP-v1");
    assert!(grant_json.get("account").is_none());
    let verified = verify(VerifyInput {
        token: grant.token().as_bytes(),
        public_key_sec1: &public,
        expected_issuer: ISSUER,
        expected_audience: AUDIENCE,
        device_key_thumbprint: enrollment.device_thumbprint(),
        wall_clock_unix_seconds: grant.authenticated_server_time_unix_seconds(),
        last_trusted_server_unix_seconds: grant.authenticated_server_time_unix_seconds(),
    })
    .unwrap();
    assert_eq!(verified.grant, Grant::Supporter);
}

#[test]
fn strict_wire_rejects_account_injection_unknown_fields_and_padded_base64() {
    assert!(DeviceChallengeRequest::decode(
        br#"{"operation":"refresh","audience":"com.superconnect.mac","account":"attacker"}"#,
    )
    .is_err());
    assert!(DeviceChallengeRequest::decode(
        br#"{"operation":"refresh","audience":"com.superconnect.mac","extra":true}"#,
    )
    .is_err());
    assert!(DeviceProofRequest::decode(
        br#"{"challengeId":"c1","publicKeySEC1Base64URL":"BA==","signatureDERBase64URL":"MAA"}"#,
    )
    .is_err());
}

#[test]
fn wrong_principal_cannot_consume_challenge_and_refund_prevents_refresh() {
    let owner = account("account-1");
    let principal = AuthenticatedAccount::from_verified_subject(owner.clone(), 1);
    let attacker = AuthenticatedAccount::from_verified_subject(account("account-2"), 1);
    let signing_key = SigningKey::from_bytes((&[7u8; 32]).into()).unwrap();
    let mut app = application();
    app.apply_verified_store_event(event(&owner, EventDisposition::Active, 1))
        .unwrap();
    let request = DeviceChallengeRequest::decode(
        br#"{"operation":"enroll","audience":"com.superconnect.mac"}"#,
    )
    .unwrap();
    let challenge = app
        .begin_device_proof(
            &principal,
            request,
            ChallengeMaterial::new("enroll-1", [0x11; 32]).unwrap(),
            NOW + 2,
        )
        .unwrap();
    let proof = proof_request(&challenge, &signing_key);
    assert!(app
        .enroll_device(&attacker, proof.clone(), NOW + 3)
        .is_err());
    app.enroll_device(&principal, proof, NOW + 3).unwrap();
    app.apply_verified_store_event(event(&owner, EventDisposition::Revoked, 2))
        .unwrap();

    let refresh = app
        .begin_device_proof(
            &principal,
            DeviceChallengeRequest::decode(
                br#"{"operation":"refresh","audience":"com.superconnect.mac"}"#,
            )
            .unwrap(),
            ChallengeMaterial::new("refresh-1", [0x22; 32]).unwrap(),
            NOW + 4,
        )
        .unwrap();
    assert!(app
        .refresh_grant(
            &principal,
            proof_request(&refresh, &signing_key),
            NOW + 5,
            "grant-after-refund",
        )
        .is_err());
}
