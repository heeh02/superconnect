use axum::body::Body;
use axum::http::{header, Method, Request, StatusCode};
use hmac::{Hmac, Mac};
use sha2::Sha256;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use superconnect_license_service_domain::{
    ClockError, DurableLicenseApplication, EmailActivationKey, LicenseApplication, LicenseIssuer,
    Offer, PaddleApiEnvironment, PaddleNotificationHttpService, PaddleNotificationProcessor,
    PaddleNotificationQueueState, PaddleNotificationReconcileError, PaddleNotificationSecret,
    PaddleNotificationVerifier, PaddleNotificationWorker, PaddleTransactionTransport,
    PaddleTransactionTransportError, PaddleTransactionVerifier, SqliteLicenseStateStore,
    SqlitePaddleNotificationQueue, StoreProductKind, Storefront, UnixClock, VerifiedCatalogEntry,
    VerifiedProductCatalog, PADDLE_NOTIFICATION_PATH,
};
use tower::ServiceExt as _;
use zeroize::Zeroizing;

const NOW: u64 = 1_788_006_900;
const EVENT_ID: &str = "evt_01h04vsbhqc62t8hmd4z3b578c";
const SECOND_EVENT_ID: &str = "evt_01h04vsbhqc62t8hmd4z3b578d";
const TRANSACTION_ID: &str = "txn_01h04vsbhqc62t8hmd4z3b578c";
const ADJUSTMENT_ID: &str = "adj_01h04vsbhqc62t8hmd4z3b578c";
const TRANSACTION_SEQUENCE: u64 = 1_788_006_896_000_000_000;
const ADJUSTMENT_SEQUENCE: u64 = 1_788_006_960_000_000_000;
const SUPPORTER_PRICE_ID: &str = "pri_01h04vsbhqc62t8hmd4z3b578c";
const ALL_DEVICE_PRICE_ID: &str = "pri_01h04vsbhqc62t8hmd4z3b578d";
const SECRET: &str = "pdl_ntfset_test_secret";
static DATABASE_COUNTER: AtomicU64 = AtomicU64::new(1);

#[derive(Clone, Copy)]
struct FixtureClock;

impl UnixClock for FixtureClock {
    fn now_unix_seconds(&self) -> Result<u64, ClockError> {
        Ok(NOW)
    }
}

#[test]
fn signature_verification_emits_only_typed_reconciliation_triggers() {
    let verifier = verifier();
    let transaction = transaction_notification(EVENT_ID, TRANSACTION_ID);
    let trigger = verifier
        .verify(&signature(NOW, &transaction), &transaction, NOW)
        .unwrap();
    assert_eq!(trigger.event_id(), EVENT_ID);
    assert_eq!(trigger.transaction_id(), TRANSACTION_ID);

    let adjustment = adjustment_notification(SECOND_EVENT_ID, TRANSACTION_ID);
    assert_eq!(
        verifier
            .verify(&signature(NOW, &adjustment), &adjustment, NOW)
            .unwrap()
            .transaction_id(),
        TRANSACTION_ID
    );
    let mut tampered = transaction.clone();
    tampered.push(b' ');
    assert!(verifier
        .verify(&signature(NOW, &transaction), &tampered, NOW)
        .is_err());
    assert!(verifier
        .verify(&signature(NOW - 301, &transaction), &transaction, NOW)
        .is_err());
    assert!(verifier
        .verify(
            &signature(NOW, br#"{"event_type":"transaction.paid"}"#),
            br#"{"event_type":"transaction.paid"}"#,
            NOW,
        )
        .is_err());
}

#[test]
fn durable_queue_deduplicates_leases_retries_and_completes() {
    let path = temporary_database();
    let queue = SqlitePaddleNotificationQueue::open(&path, 3).unwrap();
    let body = transaction_notification(EVENT_ID, TRANSACTION_ID);
    let trigger = verifier()
        .verify(&signature(NOW, &body), &body, NOW)
        .unwrap();
    assert_eq!(
        queue.enqueue(&trigger, NOW).unwrap(),
        superconnect_license_service_domain::PaddleNotificationEnqueueOutcome::Queued
    );
    assert_eq!(
        queue.enqueue(&trigger, NOW).unwrap(),
        superconnect_license_service_domain::PaddleNotificationEnqueueOutcome::AlreadyPresent
    );
    let lease = queue.lease(NOW, 30).unwrap().unwrap();
    assert_eq!(lease.transaction_id(), TRANSACTION_ID);
    assert_eq!(lease.adjustment_id(), None);
    assert_eq!(lease.required_provider_sequence(), TRANSACTION_SEQUENCE);
    assert_eq!(lease.attempts(), 1);
    queue.retry(&lease, NOW, 5).unwrap();
    assert_eq!(
        queue.state(EVENT_ID).unwrap(),
        Some(PaddleNotificationQueueState::Pending)
    );
    assert!(queue.lease(NOW + 4, 30).unwrap().is_none());
    let lease = queue.lease(NOW + 5, 30).unwrap().unwrap();
    queue.complete(&lease, NOW + 5).unwrap();
    assert_eq!(
        queue.state(EVENT_ID).unwrap(),
        Some(PaddleNotificationQueueState::Completed)
    );

    let exhausted_path = temporary_database();
    let exhausted = SqlitePaddleNotificationQueue::open(&exhausted_path, 1).unwrap();
    exhausted.enqueue(&trigger, NOW).unwrap();
    let _abandoned = exhausted.lease(NOW, 1).unwrap().unwrap();
    let recovered = exhausted.lease(NOW + 1, 1).unwrap().unwrap();
    assert_eq!(recovered.attempts(), 1);
    exhausted.retry(&recovered, NOW + 1, 5).unwrap();
    assert_eq!(
        exhausted.state(EVENT_ID).unwrap(),
        Some(PaddleNotificationQueueState::Pending)
    );
    cleanup(&path);
    cleanup(&exhausted_path);
}

#[tokio::test]
async fn http_route_verifies_then_durably_accepts_before_success() {
    let path = temporary_database();
    let queue = SqlitePaddleNotificationQueue::open(&path, 60).unwrap();
    let router = PaddleNotificationHttpService::new(verifier(), queue.clone(), FixtureClock, 2)
        .unwrap()
        .router();
    let body = transaction_notification(EVENT_ID, TRANSACTION_ID);
    let accepted = router
        .clone()
        .oneshot(notification_request(&signature(NOW, &body), &body))
        .await
        .unwrap();
    assert_eq!(accepted.status(), StatusCode::OK);
    assert_eq!(
        queue.state(EVENT_ID).unwrap(),
        Some(PaddleNotificationQueueState::Pending)
    );
    let replay = router
        .clone()
        .oneshot(notification_request(&signature(NOW, &body), &body))
        .await
        .unwrap();
    assert_eq!(replay.status(), StatusCode::OK);
    let rejected = router
        .oneshot(notification_request("ts=1788006900;h1=00", &body))
        .await
        .unwrap();
    assert_eq!(rejected.status(), StatusCode::BAD_REQUEST);
    cleanup(&path);
}

#[test]
fn processor_requeries_current_transaction_and_revokes_after_refund() {
    let path = temporary_database();
    let (processor, response) = processor_fixture(&path);
    let paid = processor
        .reconcile(TRANSACTION_ID, None, TRANSACTION_SEQUENCE)
        .unwrap();
    assert_eq!(
        paid.effective_grant,
        Some(superconnect_license_service_domain::EffectiveGrant::Supporter)
    );

    assert_eq!(
        processor
            .reconcile(TRANSACTION_ID, Some(ADJUSTMENT_ID), ADJUSTMENT_SEQUENCE)
            .unwrap_err(),
        PaddleNotificationReconcileError::Retry
    );
    *response.lock().unwrap() = transaction_json(Some(
        r#"[{"id":"adj_01h04vsbhqc62t8hmd4z3b578c","action":"refund","status":"approved","updated_at":"2026-08-29T12:36:00Z"}]"#,
    ));
    let refunded = processor
        .reconcile(TRANSACTION_ID, Some(ADJUSTMENT_ID), ADJUSTMENT_SEQUENCE)
        .unwrap();
    assert_eq!(refunded.effective_grant, None);
    cleanup(&path);
}

#[test]
fn worker_drains_verified_trigger_and_records_completion() {
    let path = temporary_database();
    let queue = SqlitePaddleNotificationQueue::open(&path, 3).unwrap();
    let (processor, _response) = processor_fixture(&path);
    let body = transaction_notification(EVENT_ID, TRANSACTION_ID);
    let trigger = verifier()
        .verify(&signature(NOW, &body), &body, NOW)
        .unwrap();
    queue.enqueue(&trigger, NOW).unwrap();
    let handle = PaddleNotificationWorker::new(queue.clone(), processor)
        .start()
        .unwrap();
    for _ in 0..80 {
        if queue.state(EVENT_ID).unwrap() == Some(PaddleNotificationQueueState::Completed) {
            break;
        }
        std::thread::sleep(Duration::from_millis(25));
    }
    assert_eq!(
        queue.state(EVENT_ID).unwrap(),
        Some(PaddleNotificationQueueState::Completed)
    );
    handle.shutdown_and_join().unwrap();
    cleanup(&path);
}

#[test]
fn adjustment_trigger_survives_restart_and_waits_for_current_provider_version() {
    let path = temporary_database();
    let (processor, response) = processor_fixture(&path);
    let paid = processor
        .reconcile(TRANSACTION_ID, None, TRANSACTION_SEQUENCE)
        .unwrap();
    assert_eq!(
        paid.effective_grant,
        Some(superconnect_license_service_domain::EffectiveGrant::Supporter)
    );
    let body = adjustment_notification(SECOND_EVENT_ID, TRANSACTION_ID);
    let trigger = verifier()
        .verify(&signature(NOW, &body), &body, NOW)
        .unwrap();
    SqlitePaddleNotificationQueue::open(&path, 3)
        .unwrap()
        .enqueue(&trigger, NOW)
        .unwrap();

    let queue = SqlitePaddleNotificationQueue::open(&path, 3).unwrap();
    let lease = queue.lease(NOW, 30).unwrap().unwrap();
    assert_eq!(lease.adjustment_id(), Some(ADJUSTMENT_ID));
    assert_eq!(lease.required_provider_sequence(), ADJUSTMENT_SEQUENCE);
    assert_eq!(
        processor
            .reconcile(
                lease.transaction_id(),
                lease.adjustment_id(),
                lease.required_provider_sequence(),
            )
            .unwrap_err(),
        PaddleNotificationReconcileError::Retry
    );
    queue.retry(&lease, NOW, 1).unwrap();
    assert_eq!(
        queue.state(SECOND_EVENT_ID).unwrap(),
        Some(PaddleNotificationQueueState::Pending)
    );

    *response.lock().unwrap() = transaction_json(Some(
        r#"[{"id":"adj_01h04vsbhqc62t8hmd4z3b578c","action":"refund","status":"approved","updated_at":"2026-08-29T12:36:00Z"}]"#,
    ));
    let lease = queue.lease(NOW + 1, 30).unwrap().unwrap();
    let refunded = processor
        .reconcile(
            lease.transaction_id(),
            lease.adjustment_id(),
            lease.required_provider_sequence(),
        )
        .unwrap();
    assert_eq!(refunded.effective_grant, None);
    queue.complete(&lease, NOW + 1).unwrap();
    assert_eq!(
        queue.state(SECOND_EVENT_ID).unwrap(),
        Some(PaddleNotificationQueueState::Completed)
    );
    cleanup(&path);
}

struct MutableTransport(Arc<Mutex<Vec<u8>>>);

fn processor_fixture(
    path: &PathBuf,
) -> (
    PaddleNotificationProcessor<MutableTransport>,
    Arc<Mutex<Vec<u8>>>,
) {
    let response = Arc::new(Mutex::new(transaction_json(None)));
    let verifier = Arc::new(
        PaddleTransactionVerifier::new(
            MutableTransport(response.clone()),
            Arc::new(EmailActivationKey::new([0x44; 32]).unwrap()),
            SUPPORTER_PRICE_ID.to_owned(),
            ALL_DEVICE_PRICE_ID.to_owned(),
        )
        .unwrap(),
    );
    let application = LicenseApplication::new(
        LicenseIssuer::from_private_scalar(
            "https://license.superconnect.test",
            "test-key-1",
            [8; 32],
        )
        .unwrap(),
        ["com.superconnect.test".to_owned()],
        120,
    )
    .unwrap();
    let store = SqliteLicenseStateStore::open(path).unwrap();
    let application = Arc::new(Mutex::new(
        DurableLicenseApplication::open(application, store).unwrap(),
    ));
    (
        PaddleNotificationProcessor::new(verifier, catalog(), application),
        response,
    )
}

impl PaddleTransactionTransport for MutableTransport {
    fn environment(&self) -> PaddleApiEnvironment {
        PaddleApiEnvironment::Live
    }

    fn get_transaction(
        &self,
        transaction_id: &str,
    ) -> Result<Zeroizing<Vec<u8>>, PaddleTransactionTransportError> {
        assert_eq!(transaction_id, TRANSACTION_ID);
        Ok(Zeroizing::new(self.0.lock().unwrap().clone()))
    }
}

fn verifier() -> PaddleNotificationVerifier {
    PaddleNotificationVerifier::new(PaddleNotificationSecret::new(SECRET.to_owned()).unwrap())
}

fn signature(timestamp: u64, body: &[u8]) -> String {
    let mut mac = Hmac::<Sha256>::new_from_slice(SECRET.as_bytes()).unwrap();
    mac.update(timestamp.to_string().as_bytes());
    mac.update(b":");
    mac.update(body);
    let bytes = mac.finalize().into_bytes();
    format!("ts={timestamp};h1={}", hex(&bytes))
}

fn transaction_notification(event_id: &str, transaction_id: &str) -> Vec<u8> {
    format!(
        r#"{{"event_id":"{event_id}","event_type":"transaction.completed","occurred_at":"2026-08-29T12:35:00Z","notification_id":"ntf_01h04vsbhqc62t8hmd4z3b578c","data":{{"id":"{transaction_id}","status":"completed","updated_at":"2026-08-29T12:34:56Z"}}}}"#,
    )
    .into_bytes()
}

fn adjustment_notification(event_id: &str, transaction_id: &str) -> Vec<u8> {
    format!(
        r#"{{"event_id":"{event_id}","event_type":"adjustment.updated","occurred_at":"2026-08-29T12:36:00Z","notification_id":"ntf_01h04vsbhqc62t8hmd4z3b578d","data":{{"id":"{ADJUSTMENT_ID}","transaction_id":"{transaction_id}","updated_at":"2026-08-29T12:36:00Z"}}}}"#,
    )
    .into_bytes()
}

fn transaction_json(adjustments: Option<&str>) -> Vec<u8> {
    let adjustments =
        adjustments.map_or_else(String::new, |value| format!(",\"adjustments\":{value}"));
    format!(
        r#"{{"data":{{"id":"{TRANSACTION_ID}","status":"completed","currency_code":"CNY","collection_mode":"automatic","subscription_id":null,"updated_at":"2026-08-29T12:34:56Z","customer":{{"email":"buyer@example.com"}},"items":[{{"quantity":1,"price":{{"id":"{SUPPORTER_PRICE_ID}","billing_cycle":null}}}}],"details":{{"totals":{{"grand_total":"600","currency_code":"CNY"}}}}{adjustments}}}}}"#,
    )
    .into_bytes()
}

fn catalog() -> VerifiedProductCatalog {
    VerifiedProductCatalog::new([VerifiedCatalogEntry {
        storefront: Storefront::ApprovedDirectCheckout,
        product_id: "com.superconnect.commercial.supporter6.v1".to_owned(),
        offer: Offer::Supporter6,
        kind: StoreProductKind::NonConsumable,
        currency: "CNY".to_owned(),
        price_minor: 600,
        price_observation_sha256: [0x71; 32],
    }])
    .unwrap()
}

fn notification_request(signature: &str, body: &[u8]) -> Request<Body> {
    Request::builder()
        .method(Method::POST)
        .uri(PADDLE_NOTIFICATION_PATH)
        .header(header::CONTENT_TYPE, "application/json")
        .header("Paddle-Signature", signature)
        .body(Body::from(body.to_vec()))
        .unwrap()
}

fn temporary_database() -> PathBuf {
    std::env::temp_dir().join(format!(
        "superconnect-paddle-notifications-{}-{}.sqlite3",
        std::process::id(),
        DATABASE_COUNTER.fetch_add(1, Ordering::Relaxed),
    ))
}

fn cleanup(path: &Path) {
    for suffix in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{}{}", path.display(), suffix));
    }
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}
