use serde_json::{json, Value};
use superconnect_license_service_domain::{
    AppGalleryApplication, AppGalleryJwsTrustAnchor, AppGalleryNotificationApplication,
    AppGalleryNotificationRequest, AppGalleryNotificationVerifier, AppGalleryVerifiedNotification,
    StoreEnvironment, StoreValidationError,
};

#[path = "support/app_gallery_fixture.rs"]
mod app_gallery_fixture;
use app_gallery_fixture::{certificate_fixture, sign_raw, CertificateFixture};

fn notification_payload(notification_type: &str, notification_subtype: Option<&str>) -> Value {
    let mut value = json!({
        "notificationType": notification_type,
        "notificationRequestId": "notification-request-1",
        "notificationMetaData": {
            "environment": "NORMAL",
            "applicationId": "harmony-app-id",
            "packageName": "com.superconnect.pad",
            "type": 1,
            "purchaseToken": "harmony-token-1",
            "purchaseOrderId": "harmony-order-1"
        },
        "notificationVersion": "v3",
        "signedTime": 2_000_000_005_000_u64
    });
    if let Some(subtype) = notification_subtype {
        value["notificationSubtype"] = json!(subtype);
    }
    value
}

fn verifier(fixture: &CertificateFixture) -> AppGalleryNotificationVerifier {
    AppGalleryNotificationVerifier::new(
        AppGalleryJwsTrustAnchor::from_root_der(fixture.root_der.clone()).unwrap(),
        AppGalleryNotificationApplication::new(
            AppGalleryApplication::HarmonyOs,
            StoreEnvironment::Production,
            "harmony-app-id".to_owned(),
            "com.superconnect.pad".to_owned(),
        )
        .unwrap(),
    )
}

fn request(compact: &str) -> AppGalleryNotificationRequest {
    AppGalleryNotificationRequest::decode(
        serde_json::to_vec(&json!({"jwsNotification": compact}))
            .unwrap()
            .as_slice(),
    )
    .unwrap()
}

#[test]
fn verified_v3_notifications_are_only_deterministic_order_refresh_triggers() {
    let fixture = certificate_fixture(true, false);
    let verifier = verifier(&fixture);
    for (notification_type, subtype) in [
        ("DID_NEW_TRANSACTION", "INITIAL_BUY"),
        ("REVOKE", "REFUND_TRANSACTION"),
        ("FUTURE_ORDER_STATE", "FUTURE_SUBTYPE"),
    ] {
        let payload = notification_payload(notification_type, Some(subtype));
        let compact = sign_raw(
            &fixture,
            &serde_json::to_vec(&payload).unwrap(),
            "ES256",
            "JWT",
        );
        let request = request(&compact);
        let first_digest = match verifier.verify(&request, 2_000_000_008).unwrap() {
            AppGalleryVerifiedNotification::Refresh(trigger) => {
                assert_eq!(trigger.application(), AppGalleryApplication::HarmonyOs);
                assert_eq!(trigger.notification_request_id(), "notification-request-1");
                assert_eq!(trigger.notification_type(), notification_type);
                assert_eq!(trigger.notification_subtype(), Some(subtype));
                assert_eq!(trigger.purchase_order_id(), "harmony-order-1");
                assert_eq!(trigger.purchase_token(), "harmony-token-1");
                assert_eq!(trigger.signed_time_millis(), 2_000_000_005_000);
                *trigger.authority_jws_sha256()
            }
            AppGalleryVerifiedNotification::Test(_) => panic!("order notification became probe"),
        };
        let second_digest = match verifier.verify(&request, 2_000_000_008).unwrap() {
            AppGalleryVerifiedNotification::Refresh(trigger) => *trigger.authority_jws_sha256(),
            AppGalleryVerifiedNotification::Test(_) => panic!("order notification became probe"),
        };
        assert_eq!(first_digest, second_digest);
    }

    let payload = notification_payload("TEST", None);
    let compact = sign_raw(
        &fixture,
        &serde_json::to_vec(&payload).unwrap(),
        "ES256",
        "JWT",
    );
    let request = request(&compact);
    match verifier.verify(&request, 2_000_000_008).unwrap() {
        AppGalleryVerifiedNotification::Test(probe) => {
            assert_eq!(probe.notification_request_id(), "notification-request-1");
            assert_eq!(probe.signed_time_millis(), 2_000_000_005_000);
            assert!(probe.authority_jws_sha256().iter().any(|value| *value != 0));
        }
        AppGalleryVerifiedNotification::Refresh(_) => panic!("probe became order trigger"),
    }
}

#[test]
fn notification_signature_body_application_and_product_errors_fail_closed() {
    let fixture = certificate_fixture(true, false);
    let verifier = verifier(&fixture);
    let cases = [
        (
            "/notificationVersion",
            json!("v2"),
            StoreValidationError::Time,
        ),
        (
            "/notificationMetaData/environment",
            json!("SANDBOX"),
            StoreValidationError::Environment,
        ),
        (
            "/notificationMetaData/applicationId",
            json!("other-app"),
            StoreValidationError::Application,
        ),
        (
            "/notificationMetaData/packageName",
            json!("com.attacker"),
            StoreValidationError::Application,
        ),
        (
            "/notificationMetaData/type",
            json!(2),
            StoreValidationError::ProductKind,
        ),
        (
            "/notificationMetaData/purchaseOrderId",
            json!(""),
            StoreValidationError::Identifier,
        ),
        (
            "/signedTime",
            json!(2_000_000_309_000_u64),
            StoreValidationError::Time,
        ),
    ];
    for (pointer, replacement, expected) in cases {
        let mut payload = notification_payload("REVOKE", Some("REFUND_TRANSACTION"));
        *payload.pointer_mut(pointer).unwrap() = replacement;
        let compact = sign_raw(
            &fixture,
            &serde_json::to_vec(&payload).unwrap(),
            "ES256",
            "JWT",
        );
        let request = request(&compact);
        let actual = match verifier.verify(&request, 2_000_000_008) {
            Err(error) => error,
            Ok(_) => panic!("notification case unexpectedly passed: {pointer}"),
        };
        assert_eq!(actual, expected, "notification field: {pointer}");
    }

    let payload = notification_payload("REVOKE", Some("REFUND_TRANSACTION"));
    let mut compact = sign_raw(
        &fixture,
        &serde_json::to_vec(&payload).unwrap(),
        "ES256",
        "JWT",
    );
    let last = compact.pop().unwrap();
    compact.push(if last == 'A' { 'B' } else { 'A' });
    let request = request(&compact);
    assert!(matches!(
        verifier.verify(&request, 2_000_000_008),
        Err(StoreValidationError::Authority)
    ));

    for body in [
        br#"{"jwsNotification":"a.b.c","jwsNotification":"x.y.z"}"#.as_slice(),
        br#"{"jwsNotification":"a.b.c","grant":"all-device"}"#.as_slice(),
        br#"{}"#.as_slice(),
    ] {
        assert!(AppGalleryNotificationRequest::decode(body).is_err());
    }
}
