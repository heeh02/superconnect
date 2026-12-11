use axum::body::{to_bytes, Body};
use axum::http::{header, Method, Request, StatusCode};
use axum::{Extension, Router};
use serde_json::Value;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use superconnect_license_service_domain::{
    AccountSubject, AuthenticatedAccount, DurableLicenseApplication, EventDisposition,
    LicenseApplication, LicenseHttpService, LicenseIssuer, Offer, RateLimitConfig, SecureEntropy,
    SqliteLicenseStateStore, StoreEventGateway, StoreGatewayError, StoreReferenceRequest,
    SystemUnixClock,
};
use tower::ServiceExt as _;

mod support;

const NOW: u64 = 2_000_000_000;
const OLD_SESSION_ISSUED_AT: u64 = NOW - 100;
const NEW_SESSION_ISSUED_AT: u64 = NOW + 1;
const AUDIENCE: &str = "com.superconnect.mac";
static TEMP_COUNTER: AtomicU64 = AtomicU64::new(1);

struct FixedEntropy;
impl SecureEntropy for FixedEntropy {
    fn fill(
        &mut self,
        destination: &mut [u8],
    ) -> Result<(), superconnect_license_service_domain::EntropyError> {
        destination.fill(0x77);
        Ok(())
    }
}

struct Gateway {
    error: Option<StoreGatewayError>,
    calls: Arc<AtomicUsize>,
    barrier: Option<Arc<GatewayBarrier>>,
}

struct GatewayBarrier {
    blocked_once: AtomicBool,
    started: Mutex<Option<Sender<()>>>,
    release: Mutex<Receiver<()>>,
}

impl StoreEventGateway for Gateway {
    fn verify(
        &self,
        principal: &AuthenticatedAccount,
        request: &StoreReferenceRequest,
    ) -> Result<superconnect_license_service_domain::VerifiedStoreEvent, StoreGatewayError> {
        self.calls.fetch_add(1, Ordering::SeqCst);
        if let Some(barrier) = &self.barrier {
            if !barrier.blocked_once.swap(true, Ordering::SeqCst) {
                if let Some(started) = barrier
                    .started
                    .lock()
                    .map_err(|_| StoreGatewayError::Unavailable)?
                    .take()
                {
                    started
                        .send(())
                        .map_err(|_| StoreGatewayError::Unavailable)?;
                }
                barrier
                    .release
                    .lock()
                    .map_err(|_| StoreGatewayError::Unavailable)?
                    .recv_timeout(Duration::from_secs(5))
                    .map_err(|_| StoreGatewayError::Unavailable)?;
            }
        }
        if let Some(error) = self.error {
            return Err(error);
        }
        match request.view() {
            superconnect_license_service_domain::StoreReferenceView::ApprovedDirectCheckout {
                checkout_session_id: "checkout-http-store-1",
            } => {}
            _ => return Err(StoreGatewayError::Input),
        }
        Ok(support::verified_event(
            principal.subject(),
            "checkout-http-store-transaction-1",
            Offer::Supporter6,
            EventDisposition::Active,
            1,
            NOW,
            0x55,
        ))
    }
}

#[tokio::test]
async fn store_verify_started_before_delete_cannot_restore_with_the_old_session() {
    let (started_tx, started_rx) = mpsc::channel();
    let (release_tx, release_rx) = mpsc::channel();
    let barrier = Arc::new(GatewayBarrier {
        blocked_once: AtomicBool::new(false),
        started: Mutex::new(Some(started_tx)),
        release: Mutex::new(release_rx),
    });
    let calls = Arc::new(AtomicUsize::new(0));
    let (router, path) = router_with_gateway_and_barrier(calls.clone(), barrier);
    let old = router
        .clone()
        .layer(Extension(principal_at(OLD_SESSION_ISSUED_AT)));
    let request_task = tokio::spawn({
        let old = old.clone();
        async move {
            call(
                &old,
                request(
                    br#"{"storefront":"approved-direct-checkout","checkoutSessionId":"checkout-http-store-1"}"#,
                ),
            )
            .await
        }
    });
    tokio::task::spawn_blocking(move || started_rx.recv_timeout(Duration::from_secs(5)))
        .await
        .unwrap()
        .unwrap();
    assert_eq!(
        call(&old, deletion_request()).await.status(),
        StatusCode::NO_CONTENT
    );
    release_tx.send(()).unwrap();
    assert_eq!(request_task.await.unwrap().status(), StatusCode::FORBIDDEN);

    let fresh = router.layer(Extension(principal_at(NEW_SESSION_ISSUED_AT)));
    assert_eq!(
        call(
            &fresh,
            request(
                br#"{"storefront":"approved-direct-checkout","checkoutSessionId":"checkout-http-store-1"}"#,
            ),
        )
        .await
        .status(),
        StatusCode::OK
    );
    assert_eq!(calls.load(Ordering::SeqCst), 2);
    drop(old);
    drop(fresh);
    cleanup_database(&path);
}

#[tokio::test]
async fn store_route_requires_authentication_and_persists_idempotent_verified_event() {
    let calls = Arc::new(AtomicUsize::new(0));
    let (router, path) = router_with_gateway(None, calls.clone());
    let body =
        br#"{"storefront":"approved-direct-checkout","checkoutSessionId":"checkout-http-store-1"}"#;
    assert_eq!(
        call(&router, request(body)).await.status(),
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(calls.load(Ordering::SeqCst), 0);

    let authorized = router.clone().layer(Extension(principal()));
    let first = call(&authorized, request(body)).await;
    assert_eq!(first.status(), StatusCode::OK);
    let first = json_body(first).await;
    assert_eq!(first["contract"], "SC-LICENSE-HTTP-v1");
    assert_eq!(first["verified"], true);
    assert_eq!(first["changed"], true);
    for forbidden in [
        "account",
        "priceMinor",
        "runtimeGrant",
        "receipt",
        "transactionId",
    ] {
        assert!(first.get(forbidden).is_none());
    }

    let replay = json_body(call(&authorized, request(body)).await).await;
    assert_eq!(replay["changed"], false);
    let deleted = call(&authorized, deletion_request()).await;
    assert_eq!(deleted.status(), StatusCode::NO_CONTENT);
    assert_eq!(
        call(&authorized, request(body)).await.status(),
        StatusCode::FORBIDDEN
    );
    let fresh = router.layer(Extension(principal_at(NEW_SESSION_ISSUED_AT)));
    let restored = json_body(call(&fresh, request(body)).await).await;
    assert_eq!(restored["verified"], true);
    assert_eq!(restored["changed"], true);
    assert_eq!(calls.load(Ordering::SeqCst), 4);
    drop(authorized);
    drop(fresh);

    let application = application();
    let store = SqliteLicenseStateStore::open(&path).unwrap();
    let mut reopened = DurableLicenseApplication::open(application, store).unwrap();
    let outcome = reopened
        .apply_verified_store_event(support::verified_event(
            &account(),
            "checkout-http-store-transaction-1",
            Offer::Supporter6,
            EventDisposition::Active,
            1,
            NOW,
            0x55,
        ))
        .unwrap();
    assert!(!outcome.changed);
    assert_eq!(outcome.effective_grant.unwrap().claim(), "supporter");
    cleanup_database(&path);
}

#[tokio::test]
async fn store_route_rejects_authority_fields_and_maps_gateway_failures() {
    for (error, expected) in [
        (StoreGatewayError::Input, StatusCode::BAD_REQUEST),
        (StoreGatewayError::Rejected, StatusCode::FORBIDDEN),
        (
            StoreGatewayError::Unavailable,
            StatusCode::SERVICE_UNAVAILABLE,
        ),
    ] {
        let (router, path) = router_with_gateway(Some(error), Arc::new(AtomicUsize::new(0)));
        let router = router.layer(Extension(principal()));
        assert_eq!(
            call(
                &router,
                request(br#"{"storefront":"approved-direct-checkout","checkoutSessionId":"checkout-http-store-1"}"#),
            )
            .await
            .status(),
            expected
        );
        drop(router);
        cleanup_database(&path);
    }

    let (router, path) = router_with_gateway(None, Arc::new(AtomicUsize::new(0)));
    let router = router.layer(Extension(principal()));
    for body in [
        br#"{"storefront":"app-store","transactionId":"tx","account":"attacker"}"#.as_slice(),
        br#"{"storefront":"app-store","transactionId":"tx","priceMinor":600}"#.as_slice(),
        br#"{"storefront":"app-store","transactionId":"tx","runtimeGrant":"supporter"}"#.as_slice(),
        br#"{"storefront":"app-store","transactionId":"tx","receipt":"raw"}"#.as_slice(),
    ] {
        assert_eq!(
            call(&router, request(body)).await.status(),
            StatusCode::BAD_REQUEST
        );
    }
    let oversized = vec![b'a'; 8 * 1024 + 1];
    assert_eq!(
        call(&router, request(&oversized)).await.status(),
        StatusCode::PAYLOAD_TOO_LARGE
    );
    drop(router);
    cleanup_database(&path);
}

#[tokio::test]
async fn legacy_router_does_not_expose_store_route_without_gateway() {
    let path = temporary_database("no-store-gateway");
    let store = SqliteLicenseStateStore::open(&path).unwrap();
    let durable = DurableLicenseApplication::open(application(), store).unwrap();
    let router = LicenseHttpService::new(
        durable,
        FixedEntropy,
        SystemUnixClock,
        RateLimitConfig::new(10, 60).unwrap(),
        2,
    )
    .unwrap()
    .router()
    .layer(Extension(principal()));
    assert_eq!(
        call(
            &router,
            request(br#"{"storefront":"app-store","transactionId":"tx"}"#),
        )
        .await
        .status(),
        StatusCode::NOT_FOUND
    );
    drop(router);
    cleanup_database(&path);
}

fn router_with_gateway(
    error: Option<StoreGatewayError>,
    calls: Arc<AtomicUsize>,
) -> (Router, PathBuf) {
    let path = temporary_database("store-gateway");
    let store = SqliteLicenseStateStore::open(&path).unwrap();
    let durable = DurableLicenseApplication::open(application(), store).unwrap();
    let service = LicenseHttpService::new_with_store_gateway(
        durable,
        FixedEntropy,
        SystemUnixClock,
        RateLimitConfig::new(100, 60).unwrap(),
        4,
        Gateway {
            error,
            calls,
            barrier: None,
        },
    )
    .unwrap();
    (service.router(), path)
}

fn router_with_gateway_and_barrier(
    calls: Arc<AtomicUsize>,
    barrier: Arc<GatewayBarrier>,
) -> (Router, PathBuf) {
    let path = temporary_database("store-gateway-barrier");
    let store = SqliteLicenseStateStore::open(&path).unwrap();
    let durable = DurableLicenseApplication::open(application(), store).unwrap();
    let service = LicenseHttpService::new_with_store_gateway(
        durable,
        FixedEntropy,
        SystemUnixClock,
        RateLimitConfig::new(100, 60).unwrap(),
        4,
        Gateway {
            error: None,
            calls,
            barrier: Some(barrier),
        },
    )
    .unwrap();
    (service.router(), path)
}

fn application() -> LicenseApplication {
    LicenseApplication::new(
        LicenseIssuer::from_private_scalar(
            "https://license.superconnect.test",
            "test-key-1",
            [8; 32],
        )
        .unwrap(),
        [AUDIENCE.to_owned()],
        120,
    )
    .unwrap()
}

fn principal() -> AuthenticatedAccount {
    principal_at(OLD_SESSION_ISSUED_AT)
}

fn principal_at(session_issued_at_unix_seconds: u64) -> AuthenticatedAccount {
    AuthenticatedAccount::from_verified_subject(account(), session_issued_at_unix_seconds)
}

fn account() -> AccountSubject {
    AccountSubject::parse("account-http-store-1").unwrap()
}

fn request(body: &[u8]) -> Request<Body> {
    Request::builder()
        .method(Method::POST)
        .uri("/v1/store/verify")
        .header(header::CONTENT_TYPE, "application/json")
        .body(Body::from(body.to_vec()))
        .unwrap()
}

fn deletion_request() -> Request<Body> {
    Request::builder()
        .method(Method::POST)
        .uri("/v1/account/delete")
        .header(header::CONTENT_TYPE, "application/json")
        .body(Body::from(r#"{"confirm":true}"#))
        .unwrap()
}

async fn call(router: &Router, request: Request<Body>) -> axum::response::Response {
    router.clone().oneshot(request).await.unwrap()
}

async fn json_body(response: axum::response::Response) -> Value {
    let bytes = to_bytes(response.into_body(), 16 * 1024).await.unwrap();
    serde_json::from_slice(&bytes).unwrap()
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
