use p256::ecdsa::signature::Signer as _;
use p256::ecdsa::{Signature, SigningKey};
use serde_json::json;
use sha2::{Digest, Sha256};
use superconnect_license_service_domain::{
    device_proof_message, DeviceProofChallenge, DeviceProofOperation,
};

fn main() {
    let signing_key = SigningKey::from_bytes((&[7u8; 32]).into()).expect("fixed private scalar");
    let public_key = signing_key.verifying_key().to_encoded_point(false);
    let challenge = DeviceProofChallenge {
        id: "refresh-vector-1".to_owned(),
        operation: DeviceProofOperation::Refresh,
        audience: "com.superconnect.mac".to_owned(),
        nonce: [0x22; 32],
        expires_at_unix_seconds: 2_000_000_122,
    };
    let message = device_proof_message(&challenge, public_key.as_bytes()).expect("proof message");
    let signature: Signature = signing_key.sign(&message);
    let vector = json!({
        "contract": "SC-DEVICE-PROOF-v1",
        "operation": "refresh",
        "audience": challenge.audience,
        "challengeId": challenge.id,
        "nonceHex": encode_hex(&challenge.nonce),
        "expiresAtUnixSeconds": challenge.expires_at_unix_seconds,
        "publicKeySEC1Hex": encode_hex(public_key.as_bytes()),
        "deviceKeyThumbprintHex": encode_hex(&Sha256::digest(public_key.as_bytes())),
        "messageHex": encode_hex(&message),
        "signatureDERHex": encode_hex(signature.to_der().as_bytes()),
    });
    println!(
        "{}",
        serde_json::to_string_pretty(&vector).expect("vector JSON")
    );
}

fn encode_hex(bytes: &[u8]) -> String {
    let mut output = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        use std::fmt::Write as _;
        write!(&mut output, "{byte:02x}").expect("string write");
    }
    output
}
