use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use serde_json::{json, Value};
use superconnect_license_service_domain::{
    admit_approved_direct_checkout, AccountSubject, ApprovedCheckoutClaims,
    ApprovedCheckoutReference, ApprovedCheckoutState, ApprovedCheckoutVerifier,
    AuthenticatedAccount, DeviceEnrollment, DeviceThumbprint, LicenseIssuer, LicenseLedger, Offer,
    StoreEnvironment, StoreProductKind, StoreValidationError, Storefront, VerifiedCatalogEntry,
    VerifiedProductCatalog,
};

const SERVER_TIME: u64 = 2_000_000_002;
const GRANT_TIME: u64 = 2_000_000_005;
const ISSUER: &str = "https://license.superconnect.test";
const DEFAULT_AUDIENCE: &str = "com.superconnect.mac";

struct Checkout(ApprovedCheckoutClaims);

impl ApprovedCheckoutVerifier for Checkout {
    fn verify_checkout(
        &self,
        _reference: &ApprovedCheckoutReference,
    ) -> Result<ApprovedCheckoutClaims, StoreValidationError> {
        Ok(self.0.clone())
    }
}

fn main() {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    let audience = match arguments.as_slice() {
        [] => DEFAULT_AUDIENCE,
        [flag, value]
            if flag == "--audience"
                && matches!(
                    value.as_str(),
                    "com.superconnect.ipad" | "com.superconnect.harmony"
                ) =>
        {
            value
        }
        _ => panic!(
            "usage: generate_exchange_vector [--audience com.superconnect.ipad|com.superconnect.harmony]"
        ),
    };
    let device_vector_path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../commercial/test-vectors/sc-device-proof-v1.json"
    );
    let device: Value =
        serde_json::from_slice(&std::fs::read(device_vector_path).expect("device proof vector"))
            .expect("device proof JSON");
    let thumbprint: [u8; 32] = decode_hex(
        device["deviceKeyThumbprintHex"]
            .as_str()
            .expect("device thumbprint"),
    )
    .try_into()
    .expect("device thumbprint length");
    let account = AccountSubject::parse("account-exchange-1").expect("account");
    let catalog = VerifiedProductCatalog::new([VerifiedCatalogEntry {
        storefront: Storefront::ApprovedDirectCheckout,
        product_id: "fixture-supporter-6".to_owned(),
        offer: Offer::Supporter6,
        kind: StoreProductKind::NonConsumable,
        currency: "CNY".to_owned(),
        price_minor: 600,
        price_observation_sha256: [0x22; 32],
    }])
    .expect("verified catalog");
    let reference = ApprovedCheckoutReference {
        checkout_session_id: "checkout-session-exchange-1".to_owned(),
        expected_account_binding: account.as_str().to_owned(),
    };
    let event = admit_approved_direct_checkout(
        &Checkout(ApprovedCheckoutClaims {
            checkout_session_id: reference.checkout_session_id.clone(),
            transaction_id: "checkout-exchange-1".to_owned(),
            account_binding: reference.expected_account_binding.clone(),
            product_id: "fixture-supporter-6".to_owned(),
            product_kind: StoreProductKind::NonConsumable,
            environment: StoreEnvironment::Production,
            currency: "CNY".to_owned(),
            price_minor: 600,
            state: ApprovedCheckoutState::Paid,
            authority_sequence: 1,
            observed_at_unix_seconds: 2_000_000_001,
            authority_receipt_sha256: [0x33; 32],
            authority_response_sha256: [0x33; 32],
        }),
        &catalog,
        &AuthenticatedAccount::from_verified_subject(account.clone(), 1),
        &reference,
    )
    .expect("verified purchase");
    let mut ledger = LicenseLedger::default();
    ledger.apply_store_event(event).expect("verified purchase");
    ledger
        .enroll_device(DeviceEnrollment {
            account: account.clone(),
            audience: audience.to_owned(),
            thumbprint: DeviceThumbprint(thumbprint),
            proof_receipt_sha256: [0x55; 32],
            enrolled_at_unix_seconds: SERVER_TIME,
        })
        .expect("device enrollment");
    let issuer =
        LicenseIssuer::from_private_scalar(ISSUER, "test-key-1", [8; 32]).expect("license issuer");
    let token = issuer
        .issue(
            &ledger,
            &account,
            DeviceThumbprint(thumbprint),
            GRANT_TIME,
            "exchange-grant-1",
        )
        .expect("device grant");
    let nonce = decode_hex(device["nonceHex"].as_str().expect("nonce"));
    let result = json!({
        "contract": "superconnect.license-service-exchange-vector.v1",
        "generator": "cargo run --locked --manifest-path services/licensing/Cargo.toml --example generate_exchange_vector",
        "issuer": ISSUER,
        "audience": audience,
        "licensePublicKeySEC1Hex": encode_hex(&issuer.public_key_sec1()),
        "devicePublicKeySEC1Hex": device["publicKeySEC1Hex"],
        "deviceKeyThumbprintHex": device["deviceKeyThumbprintHex"],
        "signatureDERHex": device["signatureDERHex"],
        "refreshChallenge": {
            "contract": "SC-LICENSE-HTTP-v1",
            "operation": "refresh",
            "audience": audience,
            "challengeId": device["challengeId"],
            "nonceBase64URL": URL_SAFE_NO_PAD.encode(nonce),
            "expiresAtUnixSeconds": device["expiresAtUnixSeconds"],
            "authenticatedServerTimeUnixSeconds": SERVER_TIME
        },
        "enrollmentResponse": {
            "contract": "SC-LICENSE-HTTP-v1",
            "deviceKeyThumbprintBase64URL": URL_SAFE_NO_PAD.encode(thumbprint),
            "changed": true,
            "authenticatedServerTimeUnixSeconds": SERVER_TIME
        },
        "grantResponse": {
            "contract": "SC-LICENSE-HTTP-v1",
            "token": token,
            "authenticatedServerTimeUnixSeconds": GRANT_TIME
        },
        "expected": {
            "grant": "supporter",
            "grantVersion": 1
        }
    });
    println!(
        "{}",
        serde_json::to_string_pretty(&result).expect("exchange JSON")
    );
}

fn decode_hex(value: &str) -> Vec<u8> {
    value
        .as_bytes()
        .chunks_exact(2)
        .map(|pair| {
            u8::from_str_radix(std::str::from_utf8(pair).expect("hex UTF-8"), 16).expect("hex byte")
        })
        .collect()
}

fn encode_hex(bytes: &[u8]) -> String {
    let mut output = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        use std::fmt::Write as _;
        write!(&mut output, "{byte:02x}").expect("string write");
    }
    output
}
