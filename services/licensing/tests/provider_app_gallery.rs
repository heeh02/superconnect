use serde_json::{json, Value};
use superconnect_license_service_domain::{
    AppGalleryApplication, AppGalleryJwsTrustAnchor, AppGalleryOrderQuery,
    AppGalleryOrderReference, AppGalleryOrderVerifier, AppGalleryProviderError,
    AppGalleryProviderResponse, AppGalleryProviderTransport, AppGalleryPurchaseState,
    AppGallerySignedOrderGateway, StoreEnvironment, StoreProductKind, StoreValidationError,
};

#[path = "support/app_gallery_fixture.rs"]
mod app_gallery_fixture;
use app_gallery_fixture::{certificate_fixture, sign_raw, CertificateFixture};

const HUAWEI_ROOT_DER_SHA256: [u8; 32] = [
    0xdf, 0x21, 0xa3, 0xc0, 0x9f, 0x79, 0x54, 0x57, 0x93, 0x05, 0xf8, 0x5c, 0x64, 0xf8, 0x0c, 0xad,
    0x86, 0xf7, 0x98, 0x53, 0xee, 0x3a, 0x88, 0x7c, 0x1d, 0xec, 0x95, 0xd2, 0x18, 0xdf, 0x3a, 0x37,
];

struct Transport(Result<String, AppGalleryProviderError>);

impl AppGalleryProviderTransport for Transport {
    fn query_latest_order(
        &self,
        _query: &AppGalleryOrderQuery<'_>,
    ) -> Result<AppGalleryProviderResponse, AppGalleryProviderError> {
        AppGalleryProviderResponse::from_authenticated_query(
            self.0.clone()?,
            2_000_000_008,
            AppGalleryApplication::HarmonyOs,
            "harmony-app-id".to_owned(),
        )
    }
}

fn payload() -> Value {
    json!({
        "environment": "NORMAL",
        "purchaseOrderId": "harmony-order-1",
        "purchaseToken": "harmony-token-1",
        "applicationId": "harmony-app-id",
        "productId": "com.superconnect.commercial.supporter6.v1",
        "productType": "1",
        "purchaseTime": 2_000_000_000_000_u64,
        "finishStatus": "2",
        "needFinish": true,
        "price": 600,
        "currency": "CNY",
        "developerPayload": "account-binding-1",
        "countryCode": "CN",
        "signedTime": 2_000_000_005_000_u64
    })
}

fn gateway(
    fixture: &CertificateFixture,
    compact: String,
) -> AppGallerySignedOrderGateway<Transport> {
    let trust_anchor = AppGalleryJwsTrustAnchor::from_root_der(fixture.root_der.clone()).unwrap();
    AppGallerySignedOrderGateway::new(Transport(Ok(compact)), trust_anchor).unwrap()
}

fn reference() -> AppGalleryOrderReference {
    AppGalleryOrderReference {
        application: AppGalleryApplication::HarmonyOs,
        purchase_order_id: "harmony-order-1".to_owned(),
        purchase_token: "harmony-token-1".to_owned(),
        product_id: "com.superconnect.commercial.supporter6.v1".to_owned(),
        expected_account_binding: "account-binding-1".to_owned(),
    }
}

#[test]
fn es256_chain_purchase_refund_and_cancellation_map_to_typed_claims() {
    let official_root = AppGalleryJwsTrustAnchor::from_root_pem(include_bytes!(
        "../../../commercial/trust/huawei-cbg-root-ca-g2-public.txt"
    ))
    .unwrap();
    assert_eq!(official_root.root_der_sha256(), HUAWEI_ROOT_DER_SHA256);

    let fixture = certificate_fixture(true, false);
    let active = sign_raw(
        &fixture,
        &serde_json::to_vec(&payload()).unwrap(),
        "ES256",
        "JWT",
    );
    let claims = gateway(&fixture, active)
        .verify_order(&reference().query())
        .unwrap();
    assert_eq!(claims.environment, StoreEnvironment::Production);
    assert_eq!(claims.product_kind, StoreProductKind::NonConsumable);
    assert_eq!(claims.state, AppGalleryPurchaseState::Purchased);
    assert_eq!(claims.price_minor, 600);
    assert_eq!(claims.currency, "CNY");
    assert_eq!(claims.account_binding, "account-binding-1");
    assert_eq!(claims.authority_sequence, 2_000_000_005_000);
    assert_eq!(claims.observed_at_unix_seconds, 2_000_000_005);
    assert!(claims
        .authority_response_sha256
        .iter()
        .any(|byte| *byte != 0));

    for (reason, expected) in [
        ("1", AppGalleryPurchaseState::Refunded),
        ("0", AppGalleryPurchaseState::Cancelled),
    ] {
        let mut revoked = payload();
        revoked["purchaseOrderRevocationReasonCode"] = json!(reason);
        revoked["revocationTime"] = json!(2_000_000_006_000_u64);
        revoked["signedTime"] = json!(2_000_000_007_000_u64);
        let compact = sign_raw(
            &fixture,
            &serde_json::to_vec(&revoked).unwrap(),
            "ES256",
            "JWT",
        );
        let claims = gateway(&fixture, compact)
            .verify_order(&reference().query())
            .unwrap();
        assert_eq!(claims.state, expected);
        assert_eq!(claims.authority_sequence, 2_000_000_007_000);
    }
}

#[test]
fn signature_chain_algorithm_and_payload_ambiguity_fail_closed() {
    let fixture = certificate_fixture(true, false);
    let mut compact = sign_raw(
        &fixture,
        &serde_json::to_vec(&payload()).unwrap(),
        "ES256",
        "JWT",
    );
    let last = compact.pop().unwrap();
    compact.push(if last == 'A' { 'B' } else { 'A' });
    assert!(matches!(
        gateway(&fixture, compact).verify_order(&reference().query()),
        Err(StoreValidationError::Authority)
    ));

    for (algorithm, token_type) in [("RS256", "JWT"), ("ES256", "JWS")] {
        let compact = sign_raw(
            &fixture,
            &serde_json::to_vec(&payload()).unwrap(),
            algorithm,
            token_type,
        );
        assert!(matches!(
            gateway(&fixture, compact).verify_order(&reference().query()),
            Err(StoreValidationError::Authority)
        ));
    }

    let other_root = certificate_fixture(true, false);
    let compact = sign_raw(
        &fixture,
        &serde_json::to_vec(&payload()).unwrap(),
        "ES256",
        "JWT",
    );
    let wrong_anchor = AppGalleryJwsTrustAnchor::from_root_der(other_root.root_der).unwrap();
    let wrong_gateway =
        AppGallerySignedOrderGateway::new(Transport(Ok(compact)), wrong_anchor).unwrap();
    assert!(matches!(
        wrong_gateway.verify_order(&reference().query()),
        Err(StoreValidationError::Authority)
    ));

    for invalid_chain in [
        certificate_fixture(false, false),
        certificate_fixture(true, true),
    ] {
        let compact = sign_raw(
            &invalid_chain,
            &serde_json::to_vec(&payload()).unwrap(),
            "ES256",
            "JWT",
        );
        assert!(matches!(
            gateway(&invalid_chain, compact).verify_order(&reference().query()),
            Err(StoreValidationError::Authority)
        ));
    }

    let duplicate = br#"{"environment":"NORMAL","purchaseOrderId":"harmony-order-1","purchaseToken":"harmony-token-1","applicationId":"harmony-app-id","productId":"com.superconnect.commercial.supporter6.v1","productId":"attacker","productType":"1","purchaseTime":2000000000000,"price":600,"currency":"CNY","developerPayload":"account-binding-1","countryCode":"CN","signedTime":2000000005000}"#;
    let compact = sign_raw(&fixture, duplicate, "ES256", "JWT");
    assert!(matches!(
        gateway(&fixture, compact).verify_order(&reference().query()),
        Err(StoreValidationError::Authority)
    ));
}

#[test]
fn signed_semantics_and_provider_unavailability_remain_fail_closed_and_distinct() {
    let fixture = certificate_fixture(true, false);
    let mut sandbox = payload();
    sandbox["environment"] = json!("SANDBOX");
    let compact = sign_raw(
        &fixture,
        &serde_json::to_vec(&sandbox).unwrap(),
        "ES256",
        "JWT",
    );
    assert_eq!(
        gateway(&fixture, compact)
            .verify_order(&reference().query())
            .unwrap()
            .environment,
        StoreEnvironment::Sandbox
    );

    let cases = [
        (
            "countryCode",
            json!("US"),
            StoreValidationError::Environment,
        ),
        (
            "applicationId",
            json!("other-app-id"),
            StoreValidationError::Application,
        ),
        (
            "purchaseTime",
            json!(2_000_000_006_000_u64),
            StoreValidationError::Time,
        ),
    ];
    for (field, value, expected) in cases {
        let mut candidate = payload();
        candidate[field] = value;
        let compact = sign_raw(
            &fixture,
            &serde_json::to_vec(&candidate).unwrap(),
            "ES256",
            "JWT",
        );
        let actual = match gateway(&fixture, compact).verify_order(&reference().query()) {
            Err(error) => error,
            Ok(_) => panic!("semantic case unexpectedly passed: {field}"),
        };
        assert_eq!(actual, expected, "semantic field: {field}");
    }

    let mut incomplete_revocation = payload();
    incomplete_revocation["purchaseOrderRevocationReasonCode"] = json!("1");
    let compact = sign_raw(
        &fixture,
        &serde_json::to_vec(&incomplete_revocation).unwrap(),
        "ES256",
        "JWT",
    );
    assert!(matches!(
        gateway(&fixture, compact).verify_order(&reference().query()),
        Err(StoreValidationError::Time)
    ));

    let mut unknown_revocation = payload();
    unknown_revocation["purchaseOrderRevocationReasonCode"] = json!("999");
    unknown_revocation["revocationTime"] = json!(2_000_000_004_000_u64);
    let compact = sign_raw(
        &fixture,
        &serde_json::to_vec(&unknown_revocation).unwrap(),
        "ES256",
        "JWT",
    );
    assert!(matches!(
        gateway(&fixture, compact).verify_order(&reference().query()),
        Err(StoreValidationError::Authority)
    ));

    let trust_anchor = AppGalleryJwsTrustAnchor::from_root_der(fixture.root_der).unwrap();
    let unavailable = AppGallerySignedOrderGateway::new(
        Transport(Err(AppGalleryProviderError::Unavailable)),
        trust_anchor,
    )
    .unwrap();
    assert!(matches!(
        unavailable.verify_order(&reference().query()),
        Err(StoreValidationError::Unavailable)
    ));
}
