use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use p256::ecdsa::signature::Signer as _;
use p256::ecdsa::{Signature, SigningKey, VerifyingKey};
use serde_json::json;

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|value| format!("{value:02x}")).collect()
}

fn main() {
    let key = SigningKey::from_bytes((&[7_u8; 32]).into()).expect("fixed test key");
    let public = VerifyingKey::from(&key).to_encoded_point(false);
    let device = [0x44_u8; 32];
    let protected =
        URL_SAFE_NO_PAD.encode(br#"{"alg":"ES256","typ":"SC-LICENSE-v1","kid":"test-key-1"}"#);
    let payload = URL_SAFE_NO_PAD.encode(
        serde_json::to_vec(&json!({
            "iss": "https://license.superconnect.example",
            "sub": "account-opaque-1",
            "aud": "com.superconnect.mac",
            "cnf": URL_SAFE_NO_PAD.encode(device),
            "grant": "supporter",
            "iat": 1_999_999_970_u64,
            "exp": 2_000_000_060_u64,
            "grace_until": 2_001_209_660_u64,
            "ver": 4,
            "jti": "token-1"
        }))
        .expect("payload"),
    );
    let signing_input = format!("{protected}.{payload}");
    let signature: Signature = key.sign(signing_input.as_bytes());
    let token = format!(
        "{signing_input}.{}",
        URL_SAFE_NO_PAD.encode(signature.to_bytes())
    );
    let document = json!({
        "contract": "superconnect.sc-license-vector.v1",
        "generator": "cargo run --locked --manifest-path commercial/rust/Cargo.toml --example generate_test_vector",
        "issuer": "https://license.superconnect.example",
        "audience": "com.superconnect.mac",
        "wallClockUnixSeconds": 2_000_000_000_u64,
        "lastTrustedServerUnixSeconds": 2_000_000_000_u64,
        "deviceKeyThumbprintHex": hex(&device),
        "publicKeySEC1Hex": hex(public.as_bytes()),
        "token": token,
        "expected": {
            "grant": "supporter",
            "validity": "online",
            "issuedAtUnixSeconds": 1_999_999_970_u64,
            "expiresAtUnixSeconds": 2_000_000_060_u64,
            "offlineGraceUntilUnixSeconds": 2_001_209_660_u64,
            "grantVersion": 4
        }
    });
    println!("{}", serde_json::to_string_pretty(&document).expect("json"));
}
