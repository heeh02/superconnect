use axum::body::{to_bytes, Body};
use axum::http::{header, Method, Request, StatusCode};
use serde_json::Value;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use superconnect_license_service_domain::{
    ClockError, DurableLicenseApplication, EmailActivationHttpService, EmailActivationKey,
    EmailCodeDelivery, EmailCodeDeliveryError, EntropyError, LicenseApplication,
    LicenseHttpService, LicenseIssuer, RateLimitConfig, SecureEntropy, SqliteLicenseStateStore,
    UnixClock,
};
use tower::ServiceExt as _;

static TEMP_COUNTER: AtomicU64 = AtomicU64::new(1);

#[derive(Clone)]
struct Delivery(Arc<Mutex<Vec<(String, String)>>>);

impl EmailCodeDelivery for Delivery {
    fn deliver_code(
        &mut self,
        email: &str,
        code: &str,
        _expires_at_unix_seconds: u64,
    ) -> Result<(), EmailCodeDeliveryError> {
        self.0
            .lock()
            .unwrap()
            .push((email.to_owned(), code.to_owned()));
        Ok(())
    }
}

struct Entropy(u8);

impl SecureEntropy for Entropy {
    fn fill(&mut self, destination: &mut [u8]) -> Result<(), EntropyError> {
        for (index, byte) in destination.iter_mut().enumerate() {
            *byte = self.0.wrapping_add(index as u8);
        }
        self.0 = self.0.wrapping_add(0x29);
        Ok(())
    }
}

#[derive(Clone)]
struct Clock(Arc<Mutex<u64>>);

impl UnixClock for Clock {
    fn now_unix_seconds(&self) -> Result<u64, ClockError> {
        Ok(*self.0.lock().unwrap())
    }
}

#[tokio::test]
async fn public_routes_issue_generic_code_response_and_signed_session() {
    let deliveries = Arc::new(Mutex::new(Vec::new()));
    let clock = Clock(Arc::new(Mutex::new(2_000_000_000)));
    let service = EmailActivationHttpService::new(
        Arc::new(EmailActivationKey::new([0x61; 32]).unwrap()),
        Entropy(1),
        Delivery(deliveries.clone()),
        clock,
        4,
    )
    .unwrap();
    let router = service.router();
    let response = router
        .clone()
        .oneshot(json_request(
            "/v1/account/email/code",
            br#"{"email":"person@domain.example"}"#,
        ))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::ACCEPTED);
    assert_security_headers(&response);
    let code_response = body(response).await;
    assert_eq!(code_response["contract"], "SC-EMAIL-ACTIVATION-v1");
    assert!(code_response.get("email").is_none());
    let code = deliveries.lock().unwrap()[0].1.clone();
    let verify_body = format!(
        "{{\"requestId\":\"{}\",\"code\":\"{}\"}}",
        code_response["requestId"].as_str().unwrap(),
        code
    );
    let response = router
        .oneshot(json_request(
            "/v1/account/email/session",
            verify_body.as_bytes(),
        ))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    assert_security_headers(&response);
    let session = body(response).await;
    assert_eq!(session["contract"], "SC-EMAIL-ACTIVATION-v1");
    assert_eq!(
        session["sessionToken"].as_str().unwrap().split('.').count(),
        3
    );
}

#[tokio::test]
async fn routes_reject_shape_mime_replay_and_wrong_code_without_leaking_account() {
    let deliveries = Arc::new(Mutex::new(Vec::new()));
    let service = EmailActivationHttpService::new(
        Arc::new(EmailActivationKey::new([0x62; 32]).unwrap()),
        Entropy(3),
        Delivery(deliveries),
        Clock(Arc::new(Mutex::new(2_000_000_000))),
        2,
    )
    .unwrap();
    let router = service.router();
    let response = router
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/v1/account/email/code")
                .header(header::CONTENT_TYPE, "text/plain")
                .body(Body::from("{}"))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::UNSUPPORTED_MEDIA_TYPE);
    let response = router
        .clone()
        .oneshot(json_request(
            "/v1/account/email/code",
            br#"{"email":"person@domain.example","paid":true}"#,
        ))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::BAD_REQUEST);
    let response = router
        .oneshot(json_request(
            "/v1/account/email/session",
            br#"{"requestId":"em_missing","code":"000000"}"#,
        ))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::UNAUTHORIZED);
    assert_security_headers(&response);
    let error = body(response).await;
    assert_eq!(error["code"], "email-activation-rejected");
    assert!(error.get("account").is_none());
}

#[tokio::test]
async fn email_session_authenticates_license_routes_but_returns_no_grant() {
    let deliveries = Arc::new(Mutex::new(Vec::new()));
    let clock = Clock(Arc::new(Mutex::new(2_000_000_000)));
    let activation = EmailActivationHttpService::new(
        Arc::new(EmailActivationKey::new([0x63; 32]).unwrap()),
        Entropy(5),
        Delivery(deliveries.clone()),
        clock.clone(),
        4,
    )
    .unwrap();
    let authenticator = activation.authenticator();
    let path = temporary_database();
    let application = LicenseApplication::new(
        LicenseIssuer::from_private_scalar(
            "https://license.superconnect.test",
            "test-key-1",
            [8; 32],
        )
        .unwrap(),
        ["com.superconnect.mac".to_owned()],
        120,
    )
    .unwrap();
    let store = SqliteLicenseStateStore::open(&path).unwrap();
    let durable = DurableLicenseApplication::open(application, store).unwrap();
    let license = LicenseHttpService::new(
        durable,
        Entropy(0x31),
        clock,
        RateLimitConfig::new(10, 60).unwrap(),
        4,
    )
    .unwrap()
    .authenticated_router(authenticator);
    let router = activation.router().merge(license);

    let code_response = body(
        router
            .clone()
            .oneshot(json_request(
                "/v1/account/email/code",
                br#"{"email":"person@domain.example"}"#,
            ))
            .await
            .unwrap(),
    )
    .await;
    let code = deliveries.lock().unwrap()[0].1.clone();
    let verify = format!(
        "{{\"requestId\":\"{}\",\"code\":\"{}\"}}",
        code_response["requestId"].as_str().unwrap(),
        code
    );
    let session = body(
        router
            .clone()
            .oneshot(json_request("/v1/account/email/session", verify.as_bytes()))
            .await
            .unwrap(),
    )
    .await;
    assert!(session.get("grant").is_none());
    assert!(session.get("runtimeGrant").is_none());

    let challenge = router
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/v1/device/challenge")
                .header(header::CONTENT_TYPE, "application/json")
                .header(
                    header::AUTHORIZATION,
                    format!("Bearer {}", session["sessionToken"].as_str().unwrap()),
                )
                .body(Body::from(
                    r#"{"operation":"enroll","audience":"com.superconnect.mac"}"#,
                ))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(challenge.status(), StatusCode::OK);
    let challenge = body(challenge).await;
    assert_eq!(challenge["contract"], "SC-LICENSE-HTTP-v1");
    assert!(challenge.get("token").is_none());
    cleanup(&path);
}

fn json_request(uri: &str, bytes: &[u8]) -> Request<Body> {
    Request::builder()
        .method(Method::POST)
        .uri(uri)
        .header(header::CONTENT_TYPE, "application/json")
        .body(Body::from(bytes.to_vec()))
        .unwrap()
}

async fn body(response: axum::response::Response) -> Value {
    let bytes = to_bytes(response.into_body(), 8 * 1024).await.unwrap();
    serde_json::from_slice(&bytes).unwrap()
}

fn assert_security_headers(response: &axum::response::Response) {
    assert_eq!(response.headers()[header::CACHE_CONTROL], "no-store");
    assert_eq!(
        response.headers()[header::X_CONTENT_TYPE_OPTIONS],
        "nosniff"
    );
}

fn temporary_database() -> PathBuf {
    std::env::temp_dir().join(format!(
        "superconnect-email-activation-http-{}-{}.sqlite3",
        std::process::id(),
        TEMP_COUNTER.fetch_add(1, Ordering::Relaxed),
    ))
}

fn cleanup(path: &Path) {
    for suffix in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{}{suffix}", path.display()));
    }
}
