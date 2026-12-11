use std::sync::{Arc, Mutex};
use superconnect_license_service_domain::{
    AccountSubject, AppGalleryApplication, AppGalleryNotificationAccountResolver,
    AppGalleryNotificationAccountResolverError, AppGalleryNotificationEventSink,
    AppGalleryNotificationEventSinkError, AppGalleryNotificationRefreshGateway,
    AppGalleryNotificationWorker, AppGalleryNotificationWorkerOutcome, AppGalleryOrderClaims,
    AppGalleryOrderQuery, AppGalleryOrderVerifier, AppGalleryPurchaseState, ApplyOutcome,
    AuthenticatedAccount, EventDisposition, Offer, SqliteAppGalleryNotificationQueue,
    StoreEnvironment, StoreProductKind, StoreValidationError, Storefront, VerifiedCatalogEntry,
    VerifiedProductCatalog, VerifiedStoreEvent,
};

#[path = "support/app_gallery_fixture.rs"]
pub mod app_gallery_fixture;
use app_gallery_fixture::certificate_fixture;
#[path = "support/app_gallery_notification_fixture.rs"]
pub mod app_gallery_notification_fixture;
use app_gallery_notification_fixture::{queue_key, verified_trigger, TestDatabase};

#[derive(Clone)]
struct Verifier {
    result: Arc<Mutex<Result<AppGalleryOrderClaims, StoreValidationError>>>,
}

impl AppGalleryOrderVerifier for Verifier {
    fn verify_order(
        &self,
        query: &AppGalleryOrderQuery<'_>,
    ) -> Result<AppGalleryOrderClaims, StoreValidationError> {
        if query.application != AppGalleryApplication::HarmonyOs
            || query.purchase_order_id != "harmony-secret-order-1"
            || query.purchase_token != "harmony-secret-token-1"
        {
            return Err(StoreValidationError::Application);
        }
        self.result.lock().unwrap().clone()
    }
}

#[derive(Clone)]
struct Resolver {
    error: Arc<Mutex<Option<AppGalleryNotificationAccountResolverError>>>,
}

impl AppGalleryNotificationAccountResolver for Resolver {
    fn resolve_signed_binding(
        &self,
        signed_account_binding: &str,
    ) -> Result<AuthenticatedAccount, AppGalleryNotificationAccountResolverError> {
        if let Some(error) = *self.error.lock().unwrap() {
            return Err(error);
        }
        if signed_account_binding != "account-binding-1" {
            return Err(AppGalleryNotificationAccountResolverError::Rejected);
        }
        Ok(AuthenticatedAccount::from_verified_subject(
            AccountSubject::parse("account-1").unwrap(),
            1,
        ))
    }
}

#[derive(Default)]
struct Sink {
    error: Option<AppGalleryNotificationEventSinkError>,
    events: Vec<(EventDisposition, String, String)>,
}

impl AppGalleryNotificationEventSink for Sink {
    fn apply_notification_event(
        &mut self,
        event: VerifiedStoreEvent,
    ) -> Result<ApplyOutcome, AppGalleryNotificationEventSinkError> {
        if let Some(error) = self.error {
            return Err(error);
        }
        self.events.push((
            event.disposition(),
            event.account().as_str().to_owned(),
            event.transaction_id().to_owned(),
        ));
        Ok(ApplyOutcome {
            changed: true,
            effective_grant: None,
            grant_version: self.events.len() as u64,
        })
    }
}

fn claims(state: AppGalleryPurchaseState, sequence: u64) -> AppGalleryOrderClaims {
    AppGalleryOrderClaims {
        environment: StoreEnvironment::Production,
        application: AppGalleryApplication::HarmonyOs,
        purchase_token: "harmony-secret-token-1".to_owned(),
        purchase_order_id: "harmony-secret-order-1".to_owned(),
        product_id: "com.superconnect.commercial.supporter6.v1".to_owned(),
        product_kind: StoreProductKind::NonConsumable,
        account_binding: "account-binding-1".to_owned(),
        currency: "CNY".to_owned(),
        price_minor: 600,
        state,
        authority_sequence: sequence,
        observed_at_unix_seconds: sequence / 1000,
        authority_response_sha256: [0x55; 32],
    }
}

fn catalog() -> VerifiedProductCatalog {
    VerifiedProductCatalog::new([VerifiedCatalogEntry {
        storefront: Storefront::AppGallery,
        product_id: "com.superconnect.commercial.supporter6.v1".to_owned(),
        offer: Offer::Supporter6,
        kind: StoreProductKind::NonConsumable,
        currency: "CNY".to_owned(),
        price_minor: 600,
        price_observation_sha256: [0x66; 32],
    }])
    .unwrap()
}

fn gateway(
    verifier_result: Arc<Mutex<Result<AppGalleryOrderClaims, StoreValidationError>>>,
    resolver_error: Arc<Mutex<Option<AppGalleryNotificationAccountResolverError>>>,
) -> AppGalleryNotificationRefreshGateway<Verifier, Resolver> {
    AppGalleryNotificationRefreshGateway::new(
        Verifier {
            result: verifier_result,
        },
        Resolver {
            error: resolver_error,
        },
        catalog(),
    )
}

#[test]
fn worker_uses_latest_order_state_not_notification_type_for_purchase_and_revocation() {
    let fixture = certificate_fixture(true, false);
    let database = TestDatabase::new();
    let mut queue =
        SqliteAppGalleryNotificationQueue::open(database.path(), queue_key(0x51), 5).unwrap();
    let provider = Arc::new(Mutex::new(Ok(claims(
        AppGalleryPurchaseState::Purchased,
        2_000_000_010_000,
    ))));
    let resolver_error = Arc::new(Mutex::new(None));
    let gateway = gateway(provider.clone(), resolver_error);
    let worker = AppGalleryNotificationWorker::new(30, 5).unwrap();
    let mut sink = Sink::default();

    let revoke_notification =
        verified_trigger(&fixture, "worker-purchase", "REVOKE", "REFUND_TRANSACTION");
    queue.enqueue(&revoke_notification, 2_000_000_020).unwrap();
    assert_eq!(
        worker
            .process_next(&mut queue, &gateway, &mut sink, 2_000_000_021)
            .unwrap(),
        AppGalleryNotificationWorkerOutcome::Applied { changed: true }
    );
    assert_eq!(sink.events[0].0, EventDisposition::Active);

    *provider.lock().unwrap() = Ok(claims(AppGalleryPurchaseState::Refunded, 2_000_000_030_000));
    let purchase_notification = verified_trigger(
        &fixture,
        "worker-revoke",
        "DID_NEW_TRANSACTION",
        "INITIAL_BUY",
    );
    queue
        .enqueue(&purchase_notification, 2_000_000_031)
        .unwrap();
    assert_eq!(
        worker
            .process_next(&mut queue, &gateway, &mut sink, 2_000_000_032)
            .unwrap(),
        AppGalleryNotificationWorkerOutcome::Applied { changed: true }
    );
    assert_eq!(sink.events[1].0, EventDisposition::Revoked);
    assert_eq!(sink.events[1].1, "account-1");
    assert_eq!(sink.events[1].2, "harmony-secret-order-1");
}

#[test]
fn retryable_provider_and_sink_failures_back_off_while_rejections_dead_letter() {
    let fixture = certificate_fixture(true, false);
    let database = TestDatabase::new();
    let mut queue =
        SqliteAppGalleryNotificationQueue::open(database.path(), queue_key(0x52), 5).unwrap();
    let provider = Arc::new(Mutex::new(Err(StoreValidationError::Unavailable)));
    let resolver_error = Arc::new(Mutex::new(None));
    let gateway = gateway(provider.clone(), resolver_error.clone());
    let worker = AppGalleryNotificationWorker::new(30, 5).unwrap();
    let mut sink = Sink::default();
    let trigger = verified_trigger(
        &fixture,
        "worker-provider-retry",
        "REVOKE",
        "REFUND_TRANSACTION",
    );
    queue.enqueue(&trigger, 2_000_000_100).unwrap();
    assert_eq!(
        worker
            .process_next(&mut queue, &gateway, &mut sink, 2_000_000_101)
            .unwrap(),
        AppGalleryNotificationWorkerOutcome::Retried {
            attempts: 1,
            delay_seconds: 5,
        }
    );
    assert_eq!(
        worker
            .process_next(&mut queue, &gateway, &mut sink, 2_000_000_105)
            .unwrap(),
        AppGalleryNotificationWorkerOutcome::Idle
    );
    *provider.lock().unwrap() = Ok(claims(AppGalleryPurchaseState::Refunded, 2_000_000_110_000));
    assert_eq!(
        worker
            .process_next(&mut queue, &gateway, &mut sink, 2_000_000_106)
            .unwrap(),
        AppGalleryNotificationWorkerOutcome::Applied { changed: true }
    );

    let sink_retry = verified_trigger(
        &fixture,
        "worker-sink-retry",
        "REVOKE",
        "REFUND_TRANSACTION",
    );
    queue.enqueue(&sink_retry, 2_000_000_120).unwrap();
    sink.error = Some(AppGalleryNotificationEventSinkError::Unavailable);
    assert!(matches!(
        worker.process_next(&mut queue, &gateway, &mut sink, 2_000_000_121),
        Ok(AppGalleryNotificationWorkerOutcome::Retried { attempts: 1, .. })
    ));
    sink.error = None;
    assert!(matches!(
        worker.process_next(&mut queue, &gateway, &mut sink, 2_000_000_126),
        Ok(AppGalleryNotificationWorkerOutcome::Applied { changed: true })
    ));

    let rejected = verified_trigger(&fixture, "worker-rejected", "REVOKE", "REFUND_TRANSACTION");
    queue.enqueue(&rejected, 2_000_000_130).unwrap();
    *resolver_error.lock().unwrap() = Some(AppGalleryNotificationAccountResolverError::Rejected);
    assert_eq!(
        worker
            .process_next(&mut queue, &gateway, &mut sink, 2_000_000_131)
            .unwrap(),
        AppGalleryNotificationWorkerOutcome::DeadLettered { attempts: 1 }
    );
    assert_eq!(
        worker
            .process_next(&mut queue, &gateway, &mut sink, 2_000_000_132)
            .unwrap(),
        AppGalleryNotificationWorkerOutcome::Idle
    );
}
