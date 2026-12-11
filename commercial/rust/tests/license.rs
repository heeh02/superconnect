use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use p256::ecdsa::signature::Signer as _;
use p256::ecdsa::{Signature, SigningKey, VerifyingKey};
use serde_json::json;
use superconnect_commercial::{verify, Grant, Validity, VerifyError, VerifyInput};

const ISSUER: &str = "https://license.superconnect.example";
const AUDIENCE: &str = "com.superconnect.mac";
const NOW: u64 = 2_000_000_000;

fn signing_key() -> SigningKey {
    SigningKey::from_bytes((&[7_u8; 32]).into()).expect("fixed test key")
}

fn public_key() -> Vec<u8> {
    VerifyingKey::from(&signing_key())
        .to_encoded_point(false)
        .as_bytes()
        .to_vec()
}

fn token(payload: serde_json::Value) -> Vec<u8> {
    let protected =
        URL_SAFE_NO_PAD.encode(br#"{"alg":"ES256","typ":"SC-LICENSE-v1","kid":"test-key-1"}"#);
    let payload = URL_SAFE_NO_PAD.encode(serde_json::to_vec(&payload).expect("payload"));
    let signing_input = format!("{protected}.{payload}");
    let signature: Signature = signing_key().sign(signing_input.as_bytes());
    format!(
        "{signing_input}.{}",
        URL_SAFE_NO_PAD.encode(signature.to_bytes())
    )
    .into_bytes()
}

fn claims(grant: &str, device: &[u8; 32]) -> serde_json::Value {
    json!({
        "iss": ISSUER,
        "sub": "account-opaque-1",
        "aud": AUDIENCE,
        "cnf": URL_SAFE_NO_PAD.encode(device),
        "grant": grant,
        "iat": NOW - 30,
        "exp": NOW + 60,
        "grace_until": NOW + 60 + 14 * 24 * 60 * 60,
        "ver": 4,
        "jti": "token-1"
    })
}

fn verify_token<'a>(
    token: &'a [u8],
    key: &'a [u8],
    device: &'a [u8; 32],
    now: u64,
    trusted: u64,
) -> Result<superconnect_commercial::VerifiedGrant, VerifyError> {
    verify(VerifyInput {
        token,
        public_key_sec1: key,
        expected_issuer: ISSUER,
        expected_audience: AUDIENCE,
        device_key_thumbprint: device,
        wall_clock_unix_seconds: now,
        last_trusted_server_unix_seconds: trusted,
    })
}

#[test]
fn verifies_supporter_and_all_device() {
    let device = [0x44; 32];
    let key = public_key();
    let supporter = token(claims("supporter", &device));
    let all_device = token(claims("all-device", &device));
    let supporter = verify_token(&supporter, &key, &device, NOW, NOW).unwrap();
    let all_device = verify_token(&all_device, &key, &device, NOW, NOW).unwrap();
    assert_eq!(supporter.grant, Grant::Supporter);
    assert_eq!(all_device.grant, Grant::AllDevice);
    assert_eq!(supporter.validity, Validity::Online);
}

#[test]
fn bounded_offline_grace_is_explicit() {
    let device = [0x55; 32];
    let key = public_key();
    let signed = token(claims("supporter", &device));
    let verified = verify_token(&signed, &key, &device, NOW + 61, NOW).unwrap();
    assert_eq!(verified.validity, Validity::OfflineGrace);
}

#[test]
fn trusted_time_prevents_clock_rollback() {
    let device = [0x66; 32];
    let key = public_key();
    let signed = token(claims("supporter", &device));
    let result = verify_token(
        &signed,
        &key,
        &device,
        NOW - 1_000,
        NOW + 61 + 14 * 24 * 60 * 60,
    );
    assert_eq!(result.unwrap_err(), VerifyError::Expired);
}

#[test]
fn wrong_device_and_tamper_fail_closed() {
    let device = [0x77; 32];
    let wrong = [0x78; 32];
    let key = public_key();
    let signed = token(claims("supporter", &device));
    assert_eq!(
        verify_token(&signed, &key, &wrong, NOW, NOW).unwrap_err(),
        VerifyError::DeviceBinding
    );
    let mut tampered = signed.clone();
    let index = tampered.len() / 2;
    tampered[index] = if tampered[index] == b'A' { b'B' } else { b'A' };
    assert_eq!(
        verify_token(&tampered, &key, &device, NOW, NOW).unwrap_err(),
        VerifyError::Signature
    );
}

#[test]
fn unknown_grant_and_excessive_grace_fail() {
    let device = [0x33; 32];
    let key = public_key();
    let unknown = token(claims("custom-request", &device));
    assert_eq!(
        verify_token(&unknown, &key, &device, NOW, NOW).unwrap_err(),
        VerifyError::Grant
    );
    let mut excessive = claims("supporter", &device);
    excessive["grace_until"] = json!(NOW + 61 + 14 * 24 * 60 * 60 + 1);
    let excessive = token(excessive);
    assert_eq!(
        verify_token(&excessive, &key, &device, NOW, NOW).unwrap_err(),
        VerifyError::Temporal
    );
}

#[test]
fn duplicate_and_unknown_json_fields_fail() {
    let device = [0x22; 32];
    let key = public_key();
    let protected = URL_SAFE_NO_PAD
        .encode(br#"{"alg":"ES256","alg":"ES256","typ":"SC-LICENSE-v1","kid":"test"}"#);
    let payload =
        URL_SAFE_NO_PAD.encode(serde_json::to_vec(&claims("supporter", &device)).unwrap());
    let signing_input = format!("{protected}.{payload}");
    let signature: Signature = signing_key().sign(signing_input.as_bytes());
    let duplicate = format!(
        "{signing_input}.{}",
        URL_SAFE_NO_PAD.encode(signature.to_bytes())
    );
    assert_eq!(
        verify_token(duplicate.as_bytes(), &key, &device, NOW, NOW).unwrap_err(),
        VerifyError::Json
    );

    let mut unknown_claim = claims("supporter", &device);
    unknown_claim["price"] = json!(6);
    let unknown_claim = token(unknown_claim);
    assert_eq!(
        verify_token(&unknown_claim, &key, &device, NOW, NOW).unwrap_err(),
        VerifyError::Json
    );
}
