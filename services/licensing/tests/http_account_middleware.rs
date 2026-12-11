use axum::body::{to_bytes, Body};
use axum::http::{header, HeaderMap, Method, Request, StatusCode};
use axum::Extension;
use serde_json::Value;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use superconnect_license_service_domain::{
    AccountAuthenticationError, AccountSessionAuthenticator, AccountSubject, AuthenticatedAccount,
    DurableLicenseApplication, LicenseApplication, LicenseHttpService, LicenseIssuer,
    RateLimitConfig, SecureEntropy, SqliteLicenseStateStore, UnixClock,
};
use tower::ServiceExt as _;

const NOW: u64 = 2_000_000_000;
static TEMP_COUNTER: AtomicU64 = AtomicU64::new(1);

struct Entropy(u8);

impl SecureEntropy for Entropy {
    fn fill(
        &mut self,
        destination: &mut [u8],
    ) -> Result<(), superconnect_license_service_domain::EntropyError> {
        destination.fill(self.0);
        self.0 = self.0.wrapping_add(1);
        Ok(())
    }
}

#[derive(Clone, Copy)]
struct Clock;

impl UnixClock for Clock {
    fn now_unix_seconds(&self) -> Result<u64, superconnect_license_service_domain::ClockError> {
        Ok(NOW)
    }
}

#[derive(Clone, Copy)]
struct Authenticator;

impl AccountSessionAuthenticator for Authenticator {
    fn authenticate(
        &self,
        headers: &HeaderMap,
    ) -> Result<AuthenticatedAccount, AccountAuthenticationError> {
        let values = headers.get_all(header::AUTHORIZATION);
        if values.iter().count() != 1 {
            return Err(AccountAuthenticationError::Missing);
        }
        let value = values
            .iter()
            .next()
            .and_then(|value| value.to_str().ok())
            .ok_or(AccountAuthenticationError::Rejected)?;
        let subject = match value {
            "Bearer account-1" => "account-1",
            "Bearer account-2" => "account-2",
            "Bearer unavailable" => return Err(AccountAuthenticationError::Unavailable),
            _ => return Err(AccountAuthenticationError::Rejected),
        };
        Ok(AuthenticatedAccount::from_verified_subject(
            AccountSubject::parse(subject).map_err(|_| AccountAuthenticationError::Rejected)?,
            1,
        ))
    }
}

#[tokio::test]
async fn canonical_authenticator_controls_principal_and_rate_limit_partition() {
    let (router, path) = router(1);
    let missing = router.clone().oneshot(request(None)).await.unwrap();
    assert_eq!(missing.status(), StatusCode::UNAUTHORIZED);
    assert_security_headers(&missing);
    let rejected = router
        .clone()
        .oneshot(request(Some("Bearer rejected")))
        .await
        .unwrap();
    assert_eq!(rejected.status(), StatusCode::UNAUTHORIZED);
    let unavailable = router
        .clone()
        .oneshot(request(Some("Bearer unavailable")))
        .await
        .unwrap();
    assert_eq!(unavailable.status(), StatusCode::SERVICE_UNAVAILABLE);

    assert_eq!(
        router
            .clone()
            .oneshot(request(Some("Bearer account-1")))
            .await
            .unwrap()
            .status(),
        StatusCode::OK
    );
    assert_eq!(
        router
            .clone()
            .oneshot(request(Some("Bearer account-1")))
            .await
            .unwrap()
            .status(),
        StatusCode::TOO_MANY_REQUESTS
    );
    assert_eq!(
        router
            .oneshot(request(Some("Bearer account-2")))
            .await
            .unwrap()
            .status(),
        StatusCode::OK
    );
    cleanup(&path);
}

#[tokio::test]
async fn preinjected_principal_is_rejected_before_authenticator_can_replace_it() {
    let (router, path) = router(10);
    let attacker =
        AuthenticatedAccount::from_verified_subject(AccountSubject::parse("attacker").unwrap(), 1);
    let miscomposed = router.layer(Extension(attacker));
    let response = miscomposed
        .oneshot(request(Some("Bearer account-1")))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::INTERNAL_SERVER_ERROR);
    assert_eq!(json(response).await["code"], "principal-preinjected");
    cleanup(&path);
}

fn router(maximum_requests: u32) -> (axum::Router, PathBuf) {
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
    let router = LicenseHttpService::new(
        durable,
        Entropy(0x11),
        Clock,
        RateLimitConfig::new(maximum_requests, 60).unwrap(),
        8,
    )
    .unwrap()
    .authenticated_router(Authenticator);
    (router, path)
}

fn request(authorization: Option<&str>) -> Request<Body> {
    let mut builder = Request::builder()
        .method(Method::POST)
        .uri("/v1/device/challenge")
        .header(header::CONTENT_TYPE, "application/json");
    if let Some(value) = authorization {
        builder = builder.header(header::AUTHORIZATION, value);
    }
    builder
        .body(Body::from(
            r#"{"operation":"enroll","audience":"com.superconnect.mac"}"#,
        ))
        .unwrap()
}

async fn json(response: axum::response::Response) -> Value {
    let bytes = to_bytes(response.into_body(), 4 * 1024).await.unwrap();
    serde_json::from_slice(&bytes).unwrap()
}

fn assert_security_headers(response: &axum::response::Response) {
    assert_eq!(response.headers()[header::CACHE_CONTROL], "no-store");
    assert_eq!(
        response.headers()[header::X_CONTENT_TYPE_OPTIONS],
        "nosniff"
    );
    assert_eq!(response.headers()[header::VARY], "authorization");
}

fn temporary_database() -> PathBuf {
    let unique = TEMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    std::env::temp_dir().join(format!(
        "superconnect-account-auth-{}-{unique}.sqlite3",
        std::process::id(),
    ))
}

fn cleanup(path: &Path) {
    for suffix in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{}{suffix}", path.display()));
    }
}
