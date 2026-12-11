use axum::body::{to_bytes, Body};
use axum::http::{header, Method, Request, StatusCode};
use axum::Router;
use serde_json::{json, Value};
use superconnect_license_service_domain::{
    AppGalleryApplication, AppGalleryJwsTrustAnchor, AppGalleryNotificationApplication,
    AppGalleryNotificationHttpService, AppGalleryNotificationVerifier, ClockError,
    SqliteAppGalleryNotificationQueue, StoreEnvironment, UnixClock,
};
use tower::ServiceExt;

#[path = "support/app_gallery_fixture.rs"]
pub mod app_gallery_fixture;
use app_gallery_fixture::{certificate_fixture, CertificateFixture};
#[path = "support/app_gallery_notification_fixture.rs"]
pub mod app_gallery_notification_fixture;
use app_gallery_notification_fixture::{queue_key, signed_notification_body, TestDatabase};

#[derive(Clone, Copy)]
struct Clock(Result<u64, ClockError>);

impl UnixClock for Clock {
    fn now_unix_seconds(&self) -> Result<u64, ClockError> {
        self.0
    }
}

fn router(fixture: &CertificateFixture, database: &TestDatabase, clock: Clock) -> Router {
    let verifier = AppGalleryNotificationVerifier::new(
        AppGalleryJwsTrustAnchor::from_root_der(fixture.root_der.clone()).unwrap(),
        AppGalleryNotificationApplication::new(
            AppGalleryApplication::HarmonyOs,
            StoreEnvironment::Production,
            "harmony-app-id".to_owned(),
            "com.superconnect.pad".to_owned(),
        )
        .unwrap(),
    );
    let queue =
        SqliteAppGalleryNotificationQueue::open(database.path(), queue_key(0x71), 5).unwrap();
    AppGalleryNotificationHttpService::new(verifier, queue, clock, 2)
        .unwrap()
        .router()
}

fn request(method: Method, content_type: &str, body: Vec<u8>) -> Request<Body> {
    Request::builder()
        .method(method)
        .uri("/v1/provider/appgallery/notifications")
        .header(header::CONTENT_TYPE, content_type)
        .body(Body::from(body))
        .unwrap()
}

#[tokio::test]
async fn signed_order_notification_is_durably_enqueued_before_empty_200() {
    let fixture = certificate_fixture(true, false);
    let database = TestDatabase::new();
    let app = router(&fixture, &database, Clock(Ok(2_000_000_008)));
    let body = signed_notification_body(
        &fixture,
        "http-order-1",
        "REVOKE",
        Some("REFUND_TRANSACTION"),
    );
    for _ in 0..2 {
        let response = app
            .clone()
            .oneshot(request(
                Method::POST,
                "application/json;charset=UTF-8",
                body.clone(),
            ))
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        assert_eq!(response.headers()[header::CACHE_CONTROL], "no-store");
        assert_eq!(
            response.headers()[header::X_CONTENT_TYPE_OPTIONS],
            "nosniff"
        );
        assert!(to_bytes(response.into_body(), 1).await.unwrap().is_empty());
    }

    let mut queue =
        SqliteAppGalleryNotificationQueue::open(database.path(), queue_key(0x71), 5).unwrap();
    let lease = queue.lease_next(2_000_000_009, 10).unwrap().unwrap();
    assert_eq!(lease.trigger().notification_request_id(), "http-order-1");
    assert_eq!(lease.trigger().purchase_token(), "harmony-secret-token-1");
    queue.acknowledge(lease, 2_000_000_010).unwrap();

    let probe = signed_notification_body(&fixture, "http-test-1", "TEST", None);
    let response = app
        .oneshot(request(Method::POST, "application/json", probe))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    assert!(queue.lease_next(2_000_000_011, 10).unwrap().is_none());
}

#[tokio::test]
async fn conflicting_replay_tamper_mime_size_method_and_clock_fail_closed() {
    let fixture = certificate_fixture(true, false);
    let database = TestDatabase::new();
    let app = router(&fixture, &database, Clock(Ok(2_000_000_008)));
    let first = signed_notification_body(
        &fixture,
        "http-conflict",
        "REVOKE",
        Some("REFUND_TRANSACTION"),
    );
    let conflict = signed_notification_body(
        &fixture,
        "http-conflict",
        "FUTURE_ORDER_STATE",
        Some("FUTURE_SUBTYPE"),
    );
    assert_eq!(
        app.clone()
            .oneshot(request(Method::POST, "application/json", first.clone()))
            .await
            .unwrap()
            .status(),
        StatusCode::OK
    );
    assert_eq!(
        app.clone()
            .oneshot(request(Method::POST, "application/json", conflict))
            .await
            .unwrap()
            .status(),
        StatusCode::CONFLICT
    );

    let mut tampered: Value = serde_json::from_slice(&first).unwrap();
    let compact = tampered["jwsNotification"].as_str().unwrap();
    let mut compact = compact.to_owned();
    let last = compact.pop().unwrap();
    compact.push(if last == 'A' { 'B' } else { 'A' });
    tampered["jwsNotification"] = json!(compact);
    assert_eq!(
        app.clone()
            .oneshot(request(
                Method::POST,
                "application/json",
                serde_json::to_vec(&tampered).unwrap(),
            ))
            .await
            .unwrap()
            .status(),
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        app.clone()
            .oneshot(request(Method::POST, "text/plain", first.clone()))
            .await
            .unwrap()
            .status(),
        StatusCode::UNSUPPORTED_MEDIA_TYPE
    );
    assert_eq!(
        app.clone()
            .oneshot(request(Method::GET, "application/json", first.clone()))
            .await
            .unwrap()
            .status(),
        StatusCode::METHOD_NOT_ALLOWED
    );
    assert_eq!(
        app.clone()
            .oneshot(request(
                Method::POST,
                "application/json",
                vec![b'a'; 70 * 1024]
            ))
            .await
            .unwrap()
            .status(),
        StatusCode::PAYLOAD_TOO_LARGE
    );
    assert_eq!(
        app.clone()
            .oneshot(request(
                Method::POST,
                "application/json",
                serde_json::to_vec(&json!({"jwsNotification":"a.b.c","grant":"all-device"}))
                    .unwrap(),
            ))
            .await
            .unwrap()
            .status(),
        StatusCode::BAD_REQUEST
    );

    let unavailable_database = TestDatabase::new();
    let unavailable = router(
        &fixture,
        &unavailable_database,
        Clock(Err(ClockError::Unavailable)),
    );
    assert_eq!(
        unavailable
            .oneshot(request(Method::POST, "application/json", first))
            .await
            .unwrap()
            .status(),
        StatusCode::SERVICE_UNAVAILABLE
    );
}
