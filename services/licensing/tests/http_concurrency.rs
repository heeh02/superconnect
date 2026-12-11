use axum::body::Body;
use axum::http::{header, Method, Request, StatusCode};
use axum::Extension;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Barrier};
use superconnect_license_service_domain::{
    AccountSubject, AuthenticatedAccount, DurableLicenseApplication, EntropyError,
    EventDisposition, LicenseApplication, LicenseHttpService, LicenseIssuer, LicenseStateStore,
    Offer, RateLimitConfig, SecureEntropy, StateStoreError, StoredLicenseState, UnixClock,
};
use tower::ServiceExt as _;

mod support;

const NOW: u64 = 2_000_000_000;
const AUDIENCE: &str = "com.superconnect.mac";

struct FixedEntropy;

impl SecureEntropy for FixedEntropy {
    fn fill(&mut self, destination: &mut [u8]) -> Result<(), EntropyError> {
        destination.fill(0x66);
        Ok(())
    }
}

#[derive(Clone)]
struct FixedClock;

impl UnixClock for FixedClock {
    fn now_unix_seconds(&self) -> Result<u64, superconnect_license_service_domain::ClockError> {
        Ok(NOW)
    }
}

struct BlockingStore {
    state: Option<StoredLicenseState>,
    enabled: Arc<AtomicBool>,
    entered: Arc<Barrier>,
    release: Arc<Barrier>,
}

impl LicenseStateStore for BlockingStore {
    fn load(&mut self) -> Result<Option<StoredLicenseState>, StateStoreError> {
        Ok(self.state.clone())
    }

    fn compare_and_swap(
        &mut self,
        expected_revision: u64,
        state: &[u8],
    ) -> Result<u64, StateStoreError> {
        if self.enabled.load(Ordering::SeqCst) {
            self.entered.wait();
            self.release.wait();
        }
        let actual = self.state.as_ref().map_or(0, StoredLicenseState::revision);
        if actual != expected_revision {
            return Err(StateStoreError::Conflict);
        }
        let revision = expected_revision
            .checked_add(1)
            .ok_or(StateStoreError::RevisionExhausted)?;
        self.state = Some(StoredLicenseState::new(revision, state.to_vec())?);
        Ok(revision)
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn blocking_operation_limit_rejects_excess_work_without_queueing() {
    let enabled = Arc::new(AtomicBool::new(false));
    let entered = Arc::new(Barrier::new(2));
    let release = Arc::new(Barrier::new(2));
    let store = BlockingStore {
        state: None,
        enabled: enabled.clone(),
        entered: entered.clone(),
        release: release.clone(),
    };
    let application = LicenseApplication::new(
        LicenseIssuer::from_private_scalar(
            "https://license.superconnect.test",
            "test-key-1",
            [8; 32],
        )
        .unwrap(),
        [AUDIENCE.to_owned()],
        120,
    )
    .unwrap();
    let mut durable = DurableLicenseApplication::open(application, store).unwrap();
    durable
        .apply_verified_store_event(support::verified_event(
            &account(),
            "checkout-concurrency",
            Offer::Supporter6,
            EventDisposition::Active,
            1,
            NOW,
            0x33,
        ))
        .unwrap();
    enabled.store(true, Ordering::SeqCst);
    let router = LicenseHttpService::new(
        durable,
        FixedEntropy,
        FixedClock,
        RateLimitConfig::new(10, 60).unwrap(),
        1,
    )
    .unwrap()
    .router()
    .layer(Extension(principal()));

    let first_router = router.clone();
    let first =
        tokio::spawn(async move { first_router.oneshot(challenge_request()).await.unwrap() });
    tokio::task::spawn_blocking(move || entered.wait())
        .await
        .unwrap();
    let second = router.clone().oneshot(challenge_request()).await.unwrap();
    assert_eq!(second.status(), StatusCode::SERVICE_UNAVAILABLE);
    assert_eq!(second.headers()[header::RETRY_AFTER], "1");
    tokio::task::spawn_blocking(move || release.wait())
        .await
        .unwrap();
    assert_eq!(first.await.unwrap().status(), StatusCode::OK);
}

fn challenge_request() -> Request<Body> {
    Request::builder()
        .method(Method::POST)
        .uri("/v1/device/challenge")
        .header(header::CONTENT_TYPE, "application/json")
        .body(Body::from(
            r#"{"operation":"enroll","audience":"com.superconnect.mac"}"#,
        ))
        .unwrap()
}

fn account() -> AccountSubject {
    AccountSubject::parse("account-concurrency").unwrap()
}

fn principal() -> AuthenticatedAccount {
    AuthenticatedAccount::from_verified_subject(account(), 1)
}
