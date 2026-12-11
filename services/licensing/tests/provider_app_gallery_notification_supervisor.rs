use std::collections::VecDeque;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::time::Duration;
use superconnect_license_service_domain::{
    AppGalleryNotificationAccountResolver, AppGalleryNotificationAccountResolverError,
    AppGalleryNotificationEventSink, AppGalleryNotificationEventSinkError,
    AppGalleryNotificationProcess, AppGalleryNotificationProcessor,
    AppGalleryNotificationQueueError, AppGalleryNotificationQueueKey,
    AppGalleryNotificationQueueKeyring, AppGalleryNotificationRefreshGateway,
    AppGalleryNotificationShutdown, AppGalleryNotificationSupervisor,
    AppGalleryNotificationSupervisorConfig, AppGalleryNotificationSupervisorControl,
    AppGalleryNotificationSupervisorError, AppGalleryNotificationThreadError,
    AppGalleryNotificationThreadHandle, AppGalleryNotificationWorker,
    AppGalleryNotificationWorkerOutcome, AppGalleryOrderClaims, AppGalleryOrderQuery,
    AppGalleryOrderVerifier, ApplyOutcome, AuthenticatedAccount, ClockError, Offer,
    SqliteAppGalleryNotificationQueue, StoreProductKind, StoreValidationError, Storefront,
    UnixClock, VerifiedCatalogEntry, VerifiedProductCatalog, VerifiedStoreEvent,
};

static TEMPORARY_SEQUENCE: AtomicUsize = AtomicUsize::new(1);

struct Clock(Mutex<VecDeque<Result<u64, ClockError>>>);

impl Clock {
    fn new(values: impl IntoIterator<Item = Result<u64, ClockError>>) -> Self {
        Self(Mutex::new(values.into_iter().collect()))
    }
}

impl UnixClock for Clock {
    fn now_unix_seconds(&self) -> Result<u64, ClockError> {
        self.0
            .lock()
            .unwrap()
            .pop_front()
            .unwrap_or(Err(ClockError::Unavailable))
    }
}

struct Process {
    outcomes:
        VecDeque<Result<AppGalleryNotificationWorkerOutcome, AppGalleryNotificationQueueError>>,
    calls: Vec<u64>,
}

impl Process {
    fn new(
        outcomes: impl IntoIterator<
            Item = Result<AppGalleryNotificationWorkerOutcome, AppGalleryNotificationQueueError>,
        >,
    ) -> Self {
        Self {
            outcomes: outcomes.into_iter().collect(),
            calls: Vec::new(),
        }
    }
}

impl AppGalleryNotificationProcess for Process {
    fn process_next(
        &mut self,
        now_unix_seconds: u64,
    ) -> Result<AppGalleryNotificationWorkerOutcome, AppGalleryNotificationQueueError> {
        self.calls.push(now_unix_seconds);
        self.outcomes
            .pop_front()
            .unwrap_or(Ok(AppGalleryNotificationWorkerOutcome::Idle))
    }
}

struct Control {
    checks: AtomicUsize,
    stop_on_check: usize,
    stop_on_wait: bool,
    waits: Mutex<Vec<u64>>,
}

impl Control {
    fn new(stop_on_check: usize, stop_on_wait: bool) -> Self {
        Self {
            checks: AtomicUsize::new(0),
            stop_on_check,
            stop_on_wait,
            waits: Mutex::new(Vec::new()),
        }
    }
}

impl AppGalleryNotificationSupervisorControl for Control {
    fn shutdown_requested(&self) -> bool {
        self.checks.fetch_add(1, Ordering::SeqCst) + 1 >= self.stop_on_check
    }

    fn wait_for_shutdown(&self, seconds: u64) -> bool {
        self.waits.lock().unwrap().push(seconds);
        self.stop_on_wait
    }
}

#[test]
fn configuration_and_prestart_shutdown_fail_closed_without_processing() {
    assert!(AppGalleryNotificationSupervisorConfig::new(0).is_err());
    assert!(AppGalleryNotificationSupervisorConfig::new(301).is_err());
    let supervisor = AppGalleryNotificationSupervisor::new(
        AppGalleryNotificationSupervisorConfig::new(5).unwrap(),
        Clock::new([Ok(10)]),
        Control::new(1, false),
    );
    let mut process = Process::new([]);
    let report = supervisor.run(&mut process).unwrap();
    assert!(process.calls.is_empty());
    assert_eq!(0, report.processed());

    let shutdown = AppGalleryNotificationShutdown::default();
    shutdown.request_shutdown();
    let supervisor = AppGalleryNotificationSupervisor::new(
        AppGalleryNotificationSupervisorConfig::new(5).unwrap(),
        Clock::new([Ok(10)]),
        shutdown,
    );
    assert_eq!(
        0,
        supervisor.run(&mut Process::new([])).unwrap().processed()
    );
}

#[test]
fn outcomes_are_counted_and_idle_wait_is_shutdown_interruptible() {
    let supervisor = AppGalleryNotificationSupervisor::new(
        AppGalleryNotificationSupervisorConfig::new(7).unwrap(),
        Clock::new([Ok(10), Ok(11), Ok(12)]),
        Control::new(usize::MAX, true),
    );
    let mut process = Process::new([
        Ok(AppGalleryNotificationWorkerOutcome::Applied { changed: true }),
        Ok(AppGalleryNotificationWorkerOutcome::DeadLettered { attempts: 2 }),
        Ok(AppGalleryNotificationWorkerOutcome::Idle),
    ]);
    let report = supervisor.run(&mut process).unwrap();
    assert_eq!(vec![10, 11, 12], process.calls);
    assert_eq!(3, report.processed());
    assert_eq!(1, report.applied());
    assert_eq!(1, report.dead_lettered());
    assert_eq!(vec![7], *supervisor.control().waits.lock().unwrap());
}

#[test]
fn clock_regression_and_unavailability_terminate_supervision() {
    let supervisor = AppGalleryNotificationSupervisor::new(
        AppGalleryNotificationSupervisorConfig::new(1).unwrap(),
        Clock::new([Ok(10), Ok(9)]),
        Control::new(usize::MAX, false),
    );
    let mut process = Process::new([Ok(AppGalleryNotificationWorkerOutcome::Idle)]);
    assert_eq!(
        AppGalleryNotificationSupervisorError::ClockRegression,
        supervisor.run(&mut process).unwrap_err()
    );

    let supervisor = AppGalleryNotificationSupervisor::new(
        AppGalleryNotificationSupervisorConfig::new(1).unwrap(),
        Clock::new([Err(ClockError::Unavailable)]),
        Control::new(usize::MAX, false),
    );
    assert_eq!(
        AppGalleryNotificationSupervisorError::ClockUnavailable,
        supervisor.run(&mut Process::new([])).unwrap_err()
    );
}

#[test]
fn queue_fatal_error_is_returned_instead_of_hidden_or_retried_forever() {
    let supervisor = AppGalleryNotificationSupervisor::new(
        AppGalleryNotificationSupervisorConfig::new(1).unwrap(),
        Clock::new([Ok(10)]),
        Control::new(usize::MAX, false),
    );
    let mut process = Process::new([Err(AppGalleryNotificationQueueError::Corrupt)]);
    assert_eq!(
        AppGalleryNotificationSupervisorError::Queue(AppGalleryNotificationQueueError::Corrupt),
        supervisor.run(&mut process).unwrap_err()
    );
}

#[derive(Default)]
struct ThreadProbeState {
    entered: bool,
}

#[derive(Clone, Default)]
struct ThreadProbe {
    state: Arc<(Mutex<ThreadProbeState>, Condvar)>,
}

impl ThreadProbe {
    fn wait_until_entered(&self) {
        let (lock, wake) = &*self.state;
        let state = lock.lock().unwrap();
        let (state, _) = wake
            .wait_timeout_while(state, Duration::from_secs(5), |state| !state.entered)
            .unwrap();
        assert!(
            state.entered,
            "worker thread never entered the process step"
        );
    }
}

struct ThreadProcess {
    probe: ThreadProbe,
    drops: Arc<AtomicUsize>,
}

impl AppGalleryNotificationProcess for ThreadProcess {
    fn process_next(
        &mut self,
        _now_unix_seconds: u64,
    ) -> Result<AppGalleryNotificationWorkerOutcome, AppGalleryNotificationQueueError> {
        let (lock, wake) = &*self.probe.state;
        lock.lock().unwrap().entered = true;
        wake.notify_all();
        Ok(AppGalleryNotificationWorkerOutcome::Idle)
    }
}

impl Drop for ThreadProcess {
    fn drop(&mut self) {
        self.drops.fetch_add(1, Ordering::SeqCst);
    }
}

#[test]
fn deployment_thread_shutdown_is_interruptible_and_joined() {
    let probe = ThreadProbe::default();
    let drops = Arc::new(AtomicUsize::new(0));
    let handle = AppGalleryNotificationThreadHandle::start(
        AppGalleryNotificationSupervisorConfig::new(300).unwrap(),
        Clock::new([Ok(10)]),
        ThreadProcess {
            probe: probe.clone(),
            drops: drops.clone(),
        },
    )
    .unwrap();
    probe.wait_until_entered();
    let report = handle.shutdown_and_join().unwrap();
    assert_eq!(1, report.processed());
    assert_eq!(1, drops.load(Ordering::SeqCst));
}

#[test]
fn dropping_deployment_thread_handle_never_detaches_worker() {
    let probe = ThreadProbe::default();
    let drops = Arc::new(AtomicUsize::new(0));
    let handle = AppGalleryNotificationThreadHandle::start(
        AppGalleryNotificationSupervisorConfig::new(300).unwrap(),
        Clock::new([Ok(10)]),
        ThreadProcess {
            probe: probe.clone(),
            drops: drops.clone(),
        },
    )
    .unwrap();
    probe.wait_until_entered();
    drop(handle);
    assert_eq!(1, drops.load(Ordering::SeqCst));
}

#[test]
fn deployment_thread_join_propagates_supervisor_failure() {
    let drops = Arc::new(AtomicUsize::new(0));
    let handle = AppGalleryNotificationThreadHandle::start(
        AppGalleryNotificationSupervisorConfig::new(1).unwrap(),
        Clock::new([Ok(0)]),
        ThreadProcess {
            probe: ThreadProbe::default(),
            drops: drops.clone(),
        },
    )
    .unwrap();
    assert_eq!(
        AppGalleryNotificationThreadError::Supervisor(
            AppGalleryNotificationSupervisorError::ClockUnavailable
        ),
        handle.join().unwrap_err()
    );
    assert_eq!(1, drops.load(Ordering::SeqCst));
}

struct Verifier;

impl AppGalleryOrderVerifier for Verifier {
    fn verify_order(
        &self,
        _query: &AppGalleryOrderQuery<'_>,
    ) -> Result<AppGalleryOrderClaims, StoreValidationError> {
        Err(StoreValidationError::Unavailable)
    }
}

struct Resolver;

impl AppGalleryNotificationAccountResolver for Resolver {
    fn resolve_signed_binding(
        &self,
        _signed_account_binding: &str,
    ) -> Result<AuthenticatedAccount, AppGalleryNotificationAccountResolverError> {
        Err(AppGalleryNotificationAccountResolverError::Rejected)
    }
}

struct Sink;

impl AppGalleryNotificationEventSink for Sink {
    fn apply_notification_event(
        &mut self,
        _event: VerifiedStoreEvent,
    ) -> Result<ApplyOutcome, AppGalleryNotificationEventSinkError> {
        Err(AppGalleryNotificationEventSinkError::Rejected)
    }
}

#[test]
fn concrete_processor_owns_worker_queue_gateway_and_sink_under_supervisor() {
    let database = database_path();
    let key = AppGalleryNotificationQueueKey::new("supervisor-key".to_owned(), [0x91; 32]).unwrap();
    let keyring = AppGalleryNotificationQueueKeyring::new(key, Vec::new()).unwrap();
    let queue = SqliteAppGalleryNotificationQueue::open(&database, keyring, 5).unwrap();
    let catalog = VerifiedProductCatalog::new([VerifiedCatalogEntry {
        storefront: Storefront::AppGallery,
        product_id: "com.superconnect.commercial.supporter6.v1".to_owned(),
        offer: Offer::Supporter6,
        kind: StoreProductKind::NonConsumable,
        currency: "CNY".to_owned(),
        price_minor: 600,
        price_observation_sha256: [0x55; 32],
    }])
    .unwrap();
    let gateway = AppGalleryNotificationRefreshGateway::new(Verifier, Resolver, catalog);
    let worker = AppGalleryNotificationWorker::new(30, 5).unwrap();
    let mut processor = AppGalleryNotificationProcessor::new(worker, queue, gateway, Sink);
    let supervisor = AppGalleryNotificationSupervisor::new(
        AppGalleryNotificationSupervisorConfig::new(1).unwrap(),
        Clock::new([Ok(10)]),
        Control::new(usize::MAX, true),
    );
    let report = supervisor.run(&mut processor).unwrap();
    assert_eq!(1, report.processed());
    assert_eq!(0, report.applied());
    assert_eq!(0, report.retried());
    assert_eq!(0, report.dead_lettered());
    drop(processor);
    cleanup_database(&database);
}

fn database_path() -> PathBuf {
    std::env::temp_dir().join(format!(
        "sc-notification-supervisor-{}-{}.sqlite3",
        std::process::id(),
        TEMPORARY_SEQUENCE.fetch_add(1, Ordering::Relaxed),
    ))
}

fn cleanup_database(path: &Path) {
    for suffix in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{}{suffix}", path.display()));
    }
}
