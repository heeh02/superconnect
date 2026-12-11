use std::sync::Arc;

use sha2::{Digest, Sha256};
use superconnect_license_service_domain::{
    admit_approved_direct_checkout, AccountSubject, ApprovedCheckoutReference,
    ApprovedCheckoutState, ApprovedCheckoutVerifier, AuthenticatedAccount, EmailActivationKey,
    LicenseLedger, Offer, PaddleApiEnvironment, PaddleTransactionTransport,
    PaddleTransactionTransportError, PaddleTransactionVerifier, StoreProductKind,
    StoreValidationError, Storefront, VerifiedCatalogEntry, VerifiedProductCatalog,
};
use zeroize::Zeroizing;

const TRANSACTION_ID: &str = "txn_01h04vsbhqc62t8hmd4z3b578c";
const SUPPORTER_PRICE_ID: &str = "pri_01h04vsbhqc62t8hmd4z3b578c";
const ALL_DEVICE_PRICE_ID: &str = "pri_01h04vsbhqc62t8hmd4z3b578d";

struct FixtureTransport {
    response: Vec<u8>,
}

impl PaddleTransactionTransport for FixtureTransport {
    fn environment(&self) -> PaddleApiEnvironment {
        PaddleApiEnvironment::Live
    }

    fn get_transaction(
        &self,
        transaction_id: &str,
    ) -> Result<Zeroizing<Vec<u8>>, PaddleTransactionTransportError> {
        assert_eq!(transaction_id, TRANSACTION_ID);
        Ok(Zeroizing::new(self.response.clone()))
    }
}

#[test]
fn completed_paddle_transaction_maps_to_supporter_without_leaking_email() {
    let key = Arc::new(EmailActivationKey::new([0x41; 32]).unwrap());
    let account = key.account_subject_for_email("Buyer@Example.com").unwrap();
    let verifier = PaddleTransactionVerifier::new(
        FixtureTransport {
            response: transaction_json(
                "completed",
                "600",
                SUPPORTER_PRICE_ID,
                "Buyer@Example.com",
                None,
            ),
        },
        key,
        SUPPORTER_PRICE_ID.to_owned(),
        ALL_DEVICE_PRICE_ID.to_owned(),
    )
    .unwrap();
    let reference = reference(&account);

    let claims = verifier.verify_checkout(&reference).unwrap();

    assert_eq!(claims.checkout_session_id, TRANSACTION_ID);
    assert_eq!(claims.account_binding, account.as_str());
    assert!(!claims.account_binding.contains("Buyer"));
    assert!(!claims.account_binding.contains("Example"));
    assert_eq!(
        claims.product_id,
        "com.superconnect.commercial.supporter6.v1"
    );
    assert_eq!(claims.product_kind, StoreProductKind::NonConsumable);
    assert_eq!(claims.currency, "CNY");
    assert_eq!(claims.price_minor, 600);
    assert_eq!(claims.state, ApprovedCheckoutState::Paid);
    assert_eq!(claims.authority_sequence, 1_788_006_896_000_000_000);
    let expected_digest: [u8; 32] = Sha256::digest(transaction_json(
        "completed",
        "600",
        SUPPORTER_PRICE_ID,
        "Buyer@Example.com",
        None,
    ))
    .into();
    assert_eq!(claims.authority_response_sha256, expected_digest);
    let with_meta = PaddleTransactionVerifier::new(
        FixtureTransport {
            response: transaction_json_with_meta("request-id-that-changes"),
        },
        Arc::new(EmailActivationKey::new([0x41; 32]).unwrap()),
        SUPPORTER_PRICE_ID.to_owned(),
        ALL_DEVICE_PRICE_ID.to_owned(),
    )
    .unwrap();
    let repeated_claims = with_meta.verify_checkout(&reference).unwrap();
    assert_ne!(
        claims.authority_response_sha256,
        repeated_claims.authority_response_sha256
    );
    assert_eq!(
        claims.authority_receipt_sha256,
        repeated_claims.authority_receipt_sha256
    );

    let catalog = VerifiedProductCatalog::new([VerifiedCatalogEntry {
        storefront: Storefront::ApprovedDirectCheckout,
        product_id: "com.superconnect.commercial.supporter6.v1".to_owned(),
        offer: Offer::Supporter6,
        kind: StoreProductKind::NonConsumable,
        currency: "CNY".to_owned(),
        price_minor: 600,
        price_observation_sha256: [0x71; 32],
    }])
    .unwrap();
    let event = admit_approved_direct_checkout(
        &verifier,
        &catalog,
        &AuthenticatedAccount::from_verified_subject(account.clone(), 1),
        &reference,
    )
    .unwrap();
    assert_eq!(event.offer(), Offer::Supporter6);
    let repeated_event = admit_approved_direct_checkout(
        &with_meta,
        &catalog,
        &AuthenticatedAccount::from_verified_subject(account, 1),
        &reference,
    )
    .unwrap();
    let mut ledger = LicenseLedger::default();
    assert!(ledger.apply_store_event(event).unwrap().changed);
    assert!(!ledger.apply_store_event(repeated_event).unwrap().changed);
}

#[test]
fn approved_refund_maps_to_refunded_and_account_or_price_mismatch_fails_closed() {
    let key = Arc::new(EmailActivationKey::new([0x42; 32]).unwrap());
    let account = key.account_subject_for_email("Buyer@Example.com").unwrap();
    let refunded = PaddleTransactionVerifier::new(
        FixtureTransport {
            response: transaction_json(
                "completed",
                "600",
                SUPPORTER_PRICE_ID,
                "Buyer@Example.com",
                Some(
                    r#"[{"action":"refund","status":"approved","updated_at":"2026-08-29T12:35:00.123456Z"},{"action":"chargeback_reverse","status":"approved","updated_at":"2026-08-29T12:36:00.123457Z"}]"#,
                ),
            ),
        },
        key.clone(),
        SUPPORTER_PRICE_ID.to_owned(),
        ALL_DEVICE_PRICE_ID.to_owned(),
    )
    .unwrap();
    assert_eq!(
        refunded
            .verify_checkout(&reference(&account))
            .unwrap()
            .state,
        ApprovedCheckoutState::Refunded
    );
    let refunded_claims = refunded.verify_checkout(&reference(&account)).unwrap();
    assert_eq!(
        refunded_claims.authority_sequence,
        1_788_006_960_123_457_000
    );
    assert_eq!(refunded_claims.observed_at_unix_seconds, 1_788_006_960);

    let chargeback = PaddleTransactionVerifier::new(
        FixtureTransport {
            response: transaction_json(
                "completed",
                "600",
                SUPPORTER_PRICE_ID,
                "Buyer@Example.com",
                Some(
                    r#"[{"action":"chargeback","status":"approved","updated_at":"2026-08-29T12:36:00Z"}]"#,
                ),
            ),
        },
        key.clone(),
        SUPPORTER_PRICE_ID.to_owned(),
        ALL_DEVICE_PRICE_ID.to_owned(),
    )
    .unwrap();
    assert_eq!(
        chargeback
            .verify_checkout(&reference(&account))
            .unwrap()
            .state,
        ApprovedCheckoutState::Revoked
    );

    let all_device = PaddleTransactionVerifier::new(
        FixtureTransport {
            response: transaction_json(
                "completed",
                "6600",
                ALL_DEVICE_PRICE_ID,
                "Buyer@Example.com",
                None,
            ),
        },
        key.clone(),
        SUPPORTER_PRICE_ID.to_owned(),
        ALL_DEVICE_PRICE_ID.to_owned(),
    )
    .unwrap();
    let all_device_claims = all_device.verify_checkout(&reference(&account)).unwrap();
    assert_eq!(
        all_device_claims.product_id,
        "com.superconnect.commercial.all-device66.v1"
    );
    assert_eq!(all_device_claims.price_minor, 6600);

    let wrong_account = AccountSubject::parse("email_wrong-account").unwrap();
    assert_eq!(
        refunded.verify_checkout(&reference(&wrong_account)).err(),
        Some(StoreValidationError::AccountBinding)
    );

    let wrong_price = PaddleTransactionVerifier::new(
        FixtureTransport {
            response: transaction_json(
                "completed",
                "601",
                SUPPORTER_PRICE_ID,
                "Buyer@Example.com",
                None,
            ),
        },
        key,
        SUPPORTER_PRICE_ID.to_owned(),
        ALL_DEVICE_PRICE_ID.to_owned(),
    )
    .unwrap();
    assert_eq!(
        wrong_price.verify_checkout(&reference(&account)).err(),
        Some(StoreValidationError::Price)
    );
}

fn reference(account: &AccountSubject) -> ApprovedCheckoutReference {
    ApprovedCheckoutReference {
        checkout_session_id: TRANSACTION_ID.to_owned(),
        expected_account_binding: account.as_str().to_owned(),
    }
}

fn transaction_json(
    status: &str,
    total: &str,
    price_id: &str,
    email: &str,
    adjustments: Option<&str>,
) -> Vec<u8> {
    let adjustments_field = adjustments.map_or_else(String::new, |value| {
        format!(",\n            \"adjustments\": {value}")
    });
    format!(
        r#"{{
          "data": {{
            "id": "{TRANSACTION_ID}",
            "status": "{status}",
            "currency_code": "CNY",
            "collection_mode": "automatic",
            "subscription_id": null,
            "updated_at": "2026-08-29T12:34:56Z",
            "customer": {{"email": "{email}"}},
            "items": [{{
              "quantity": 1,
              "price": {{
                "id": "{price_id}",
                "billing_cycle": null
              }}
            }}],
            "details": {{
              "totals": {{"grand_total": "{total}", "currency_code": "CNY"}}
            }}{adjustments_field}
          }}
        }}"#
    )
    .into_bytes()
}

fn transaction_json_with_meta(request_id: &str) -> Vec<u8> {
    let mut value: serde_json::Value = serde_json::from_slice(&transaction_json(
        "completed",
        "600",
        SUPPORTER_PRICE_ID,
        "Buyer@Example.com",
        None,
    ))
    .unwrap();
    value["meta"] = serde_json::json!({"request_id": request_id});
    serde_json::to_vec(&value).unwrap()
}
