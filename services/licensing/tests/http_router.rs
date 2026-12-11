use axum::body::{to_bytes, Body};
use axum::http::{header, Method, Request, StatusCode};
use axum::{Extension, Router};
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use p256::ecdsa::signature::Signer as _;
use p256::ecdsa::{Signature, SigningKey};
use serde_json::{json, Value};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use superconnect_license_service_domain::{
    device_proof_message, AccountSubject, AuthenticatedAccount, DeviceProofChallenge,
    DeviceProofOperation, DurableLicenseApplication, EventDisposition, LicenseApplication,
    LicenseHttpService, LicenseIssuer, Offer, RateLimitConfig, SecureEntropy,
    SqliteLicenseStateStore, UnixClock,
};
use tower::ServiceExt as _;

mod support;

const NOW: u64 = 2_000_000_000;
const AUDIENCE: &str = "com.superconnect.mac";
const ISSUER: &str = "https://license.superconnect.test";
static TEMP_COUNTER: AtomicU64 = AtomicU64::new(1);

struct FixedEntropy(u8);

impl SecureEntropy for FixedEntropy {
    fn fill(
        &mut self,
        destination: &mut [u8],
    ) -> Result<(), superconnect_license_service_domain::EntropyError> {
        destination.fill(self.0);
        self.0 = self.0.wrapping_add(0x11);
        Ok(())
    }
}

#[derive(Clone)]
struct FixedClock(Arc<AtomicU64>);

impl UnixClock for FixedClock {
    fn now_unix_seconds(&self) -> Result<u64, superconnect_license_service_domain::ClockError> {
        Ok(self.0.load(Ordering::SeqCst))
    }
}

#[tokio::test]
async fn router_requires_external_principal_and_enforces_method_type_size_and_fields() {
    let (router, path, _) = router(10);
    let unauthenticated = call(
        &router,
        request(
            Method::POST,
            "/v1/device/challenge",
            Some("application/json"),
            b"{}",
        ),
    )
    .await;
    assert_eq!(unauthenticated.status(), StatusCode::UNAUTHORIZED);
    let unauthenticated_oversize = call(
        &router,
        request(
            Method::POST,
            "/v1/device/challenge",
            Some("application/json"),
            &vec![b'a'; 2_048],
        ),
    )
    .await;
    assert_eq!(unauthenticated_oversize.status(), StatusCode::UNAUTHORIZED);

    let authorized = router.layer(Extension(principal()));
    assert_eq!(
        call(
            &authorized,
            request(Method::GET, "/v1/device/challenge", None, b""),
        )
        .await
        .status(),
        StatusCode::METHOD_NOT_ALLOWED
    );
    assert_eq!(
        call(
            &authorized,
            request(
                Method::POST,
                "/v1/device/challenge",
                Some("text/plain"),
                b"{}"
            ),
        )
        .await
        .status(),
        StatusCode::UNSUPPORTED_MEDIA_TYPE
    );
    assert_eq!(
        call(
            &authorized,
            request(
                Method::POST,
                "/v1/device/challenge",
                Some("application/json"),
                &vec![b'a'; 1_025],
            ),
        )
        .await
        .status(),
        StatusCode::PAYLOAD_TOO_LARGE
    );
    assert_eq!(
        call(
            &authorized,
            request(
                Method::POST,
                "/v1/device/challenge",
                Some("application/json"),
                br#"{"operation":"enroll","audience":"com.superconnect.mac","account":"attacker"}"#,
            ),
        )
        .await
        .status(),
        StatusCode::BAD_REQUEST
    );
    let missing = call(
        &authorized,
        request(
            Method::POST,
            "/not-a-route",
            Some("application/json"),
            b"{}",
        ),
    )
    .await;
    assert_eq!(missing.status(), StatusCode::NOT_FOUND);
    assert_security_headers(&missing);
    drop(authorized);
    cleanup_database(&path);
}

#[tokio::test]
async fn authenticated_routes_complete_durable_enroll_and_refresh() {
    let (router, path, _) = router(10);
    let router = router.layer(Extension(principal()));
    let key = SigningKey::from_bytes((&[7_u8; 32]).into()).unwrap();

    let enrollment = challenge(&router, "enroll").await;
    let enrollment_proof = proof_body(&enrollment, &key);
    let response = call(
        &router,
        request(
            Method::POST,
            "/v1/device/enroll",
            Some("application/json"),
            &enrollment_proof,
        ),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    let enrollment_response = json_body(response).await;
    assert_eq!(enrollment_response["contract"], "SC-LICENSE-HTTP-v1");
    assert_eq!(enrollment_response["changed"], true);

    let refresh = challenge(&router, "refresh").await;
    let response = call(
        &router,
        request(
            Method::POST,
            "/v1/grants/refresh",
            Some("application/json"),
            &proof_body(&refresh, &key),
        ),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    let grant = json_body(response).await;
    assert_eq!(grant["contract"], "SC-LICENSE-HTTP-v1");
    assert!(grant["token"].as_str().unwrap().split('.').count() == 3);
    drop(router);
    cleanup_database(&path);
}

#[tokio::test]
async fn account_deletion_is_confirmed_idempotent_and_revokes_device_grants() {
    let (router, path, _) = router(20);
    let router = router.layer(Extension(principal()));
    let key = SigningKey::from_bytes((&[7_u8; 32]).into()).unwrap();

    let enrollment = challenge(&router, "enroll").await;
    assert_eq!(
        call(
            &router,
            request(
                Method::POST,
                "/v1/device/enroll",
                Some("application/json"),
                &proof_body(&enrollment, &key),
            ),
        )
        .await
        .status(),
        StatusCode::OK
    );
    for invalid in [
        br#"{}"#.as_slice(),
        br#"{"confirm":false}"#.as_slice(),
        br#"{"confirm":true,"account":"attacker"}"#.as_slice(),
    ] {
        assert_eq!(
            call(
                &router,
                request(
                    Method::POST,
                    "/v1/account/delete",
                    Some("application/json"),
                    invalid,
                ),
            )
            .await
            .status(),
            StatusCode::BAD_REQUEST
        );
    }
    for _ in 0..2 {
        let response = call(
            &router,
            request(
                Method::POST,
                "/v1/account/delete",
                Some("application/json"),
                br#"{"confirm":true}"#,
            ),
        )
        .await;
        assert_eq!(response.status(), StatusCode::NO_CONTENT);
        assert!(to_bytes(response.into_body(), 1).await.unwrap().is_empty());
    }

    let refresh = challenge(&router, "refresh").await;
    assert_eq!(
        call(
            &router,
            request(
                Method::POST,
                "/v1/grants/refresh",
                Some("application/json"),
                &proof_body(&refresh, &key),
            ),
        )
        .await
        .status(),
        StatusCode::FORBIDDEN
    );
    drop(router);
    cleanup_database(&path);
}

#[tokio::test]
async fn per_account_rate_limit_fails_closed_with_retry_after() {
    let (router, path, _) = router(1);
    let router = router.layer(Extension(principal()));
    let first = call(
        &router,
        request(
            Method::POST,
            "/v1/device/challenge",
            Some("application/json"),
            br#"{"operation":"enroll","audience":"com.superconnect.mac"}"#,
        ),
    )
    .await;
    assert_eq!(first.status(), StatusCode::OK);
    let second = call(
        &router,
        request(
            Method::POST,
            "/v1/device/challenge",
            Some("application/json"),
            br#"{"operation":"enroll","audience":"com.superconnect.mac"}"#,
        ),
    )
    .await;
    assert_eq!(second.status(), StatusCode::TOO_MANY_REQUESTS);
    assert_eq!(second.headers()[header::RETRY_AFTER], "60");
    assert_security_headers(&second);
    drop(router);
    cleanup_database(&path);
}

#[tokio::test]
async fn clock_regression_does_not_reset_rate_limit_window() {
    let (router, path, clock) = router(1);
    let router = router.layer(Extension(principal()));
    let body = br#"{"operation":"enroll","audience":"com.superconnect.mac"}"#;
    assert_eq!(
        call(
            &router,
            request(
                Method::POST,
                "/v1/device/challenge",
                Some("application/json"),
                body,
            ),
        )
        .await
        .status(),
        StatusCode::OK
    );
    clock.store(NOW - 1, Ordering::SeqCst);
    assert_eq!(
        call(
            &router,
            request(
                Method::POST,
                "/v1/device/challenge",
                Some("application/json"),
                body,
            ),
        )
        .await
        .status(),
        StatusCode::TOO_MANY_REQUESTS
    );
    drop(router);
    cleanup_database(&path);
}

#[tokio::test]
async fn invalid_content_type_still_consumes_authenticated_rate_budget() {
    let (router, path, _) = router(1);
    let router = router.layer(Extension(principal()));
    assert_eq!(
        call(
            &router,
            request(
                Method::POST,
                "/v1/device/challenge",
                Some("text/plain"),
                b"{}",
            ),
        )
        .await
        .status(),
        StatusCode::UNSUPPORTED_MEDIA_TYPE
    );
    assert_eq!(
        call(
            &router,
            request(
                Method::POST,
                "/v1/device/challenge",
                Some("application/json"),
                br#"{"operation":"enroll","audience":"com.superconnect.mac"}"#,
            ),
        )
        .await
        .status(),
        StatusCode::TOO_MANY_REQUESTS
    );
    drop(router);
    cleanup_database(&path);
}

fn router(maximum_requests: u32) -> (Router, PathBuf, Arc<AtomicU64>) {
    let path = temporary_database("http");
    let application = LicenseApplication::new(
        LicenseIssuer::from_private_scalar(ISSUER, "test-key-1", [8; 32]).unwrap(),
        [AUDIENCE.to_owned()],
        120,
    )
    .unwrap();
    let store = SqliteLicenseStateStore::open(&path).unwrap();
    let mut durable = DurableLicenseApplication::open(application, store).unwrap();
    durable
        .apply_verified_store_event(support::verified_event(
            &account(),
            "checkout-http-1",
            Offer::Supporter6,
            EventDisposition::Active,
            1,
            NOW,
            0x33,
        ))
        .unwrap();
    let clock = Arc::new(AtomicU64::new(NOW));
    let service = LicenseHttpService::new(
        durable,
        FixedEntropy(0x11),
        FixedClock(clock.clone()),
        RateLimitConfig::new(maximum_requests, 60).unwrap(),
        8,
    )
    .unwrap();
    (service.router(), path, clock)
}

async fn challenge(router: &Router, operation: &str) -> Value {
    let body = serde_json::to_vec(&json!({
        "operation": operation,
        "audience": AUDIENCE,
    }))
    .unwrap();
    let response = call(
        router,
        request(
            Method::POST,
            "/v1/device/challenge",
            Some("application/json"),
            &body,
        ),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    json_body(response).await
}

fn proof_body(challenge: &Value, key: &SigningKey) -> Vec<u8> {
    let operation = match challenge["operation"].as_str().unwrap() {
        "enroll" => DeviceProofOperation::Enroll,
        "refresh" => DeviceProofOperation::Refresh,
        value => panic!("unexpected operation {value}"),
    };
    let public = key.verifying_key().to_encoded_point(false);
    let challenge = DeviceProofChallenge {
        id: challenge["challengeId"].as_str().unwrap().to_owned(),
        operation,
        audience: challenge["audience"].as_str().unwrap().to_owned(),
        nonce: URL_SAFE_NO_PAD
            .decode(challenge["nonceBase64URL"].as_str().unwrap())
            .unwrap()
            .try_into()
            .unwrap(),
        expires_at_unix_seconds: challenge["expiresAtUnixSeconds"].as_u64().unwrap(),
    };
    let message = device_proof_message(&challenge, public.as_bytes()).unwrap();
    let signature: Signature = key.sign(&message);
    serde_json::to_vec(&json!({
        "challengeId": challenge.id,
        "publicKeySEC1Base64URL": URL_SAFE_NO_PAD.encode(public.as_bytes()),
        "signatureDERBase64URL": URL_SAFE_NO_PAD.encode(signature.to_der().as_bytes()),
    }))
    .unwrap()
}

fn request(method: Method, path: &str, content_type: Option<&str>, body: &[u8]) -> Request<Body> {
    let mut builder = Request::builder().method(method).uri(path);
    if let Some(content_type) = content_type {
        builder = builder.header(header::CONTENT_TYPE, content_type);
    }
    builder.body(Body::from(body.to_vec())).unwrap()
}

async fn call(router: &Router, request: Request<Body>) -> axum::response::Response {
    router.clone().oneshot(request).await.unwrap()
}

async fn json_body(response: axum::response::Response) -> Value {
    let bytes = to_bytes(response.into_body(), 16 * 1024).await.unwrap();
    serde_json::from_slice(&bytes).unwrap()
}

fn assert_security_headers(response: &axum::response::Response) {
    assert_eq!(response.headers()[header::CACHE_CONTROL], "no-store");
    assert_eq!(response.headers()["x-content-type-options"], "nosniff");
}

fn account() -> AccountSubject {
    AccountSubject::parse("account-http-1").unwrap()
}

fn principal() -> AuthenticatedAccount {
    AuthenticatedAccount::from_verified_subject(account(), 1)
}

fn temporary_database(label: &str) -> PathBuf {
    let unique = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    std::env::temp_dir().join(format!(
        "superconnect-license-{label}-{}-{unique}-{}.sqlite3",
        std::process::id(),
        TEMP_COUNTER.fetch_add(1, Ordering::Relaxed),
    ))
}

fn cleanup_database(path: &Path) {
    for suffix in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{}{suffix}", path.display()));
    }
}
