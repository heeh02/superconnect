//! Asynchronous Paddle notification reconciliation against current provider state.

use super::paddle::{PaddleTransactionTransport, PaddleTransactionVerifier};
use super::paddle_notification_queue::SqlitePaddleNotificationQueue;
use crate::api::LicenseApiError;
use crate::domain::{AccountSubject, ApplyError, ApplyOutcome};
use crate::persistence::{DurableLicenseApplication, DurableLicenseError, SqliteLicenseStateStore};
use crate::store_validation::{
    admit_approved_direct_checkout_claims, StoreValidationError, VerifiedProductCatalog,
};
use std::sync::{mpsc, Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

const LEASE_SECONDS: u64 = 30;
const IDLE_POLL_MILLIS: u64 = 5_000;
const MAX_RETRY_SECONDS: u64 = 5 * 60;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PaddleNotificationReconcileError {
    Retry,
    Rejected,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PaddleNotificationWorkerError {
    Thread,
}

pub struct PaddleNotificationProcessor<T> {
    verifier: Arc<PaddleTransactionVerifier<T>>,
    catalog: VerifiedProductCatalog,
    application: Arc<Mutex<DurableLicenseApplication<SqliteLicenseStateStore>>>,
}

impl<T: PaddleTransactionTransport> PaddleNotificationProcessor<T> {
    pub fn new(
        verifier: Arc<PaddleTransactionVerifier<T>>,
        catalog: VerifiedProductCatalog,
        application: Arc<Mutex<DurableLicenseApplication<SqliteLicenseStateStore>>>,
    ) -> Self {
        Self {
            verifier,
            catalog,
            application,
        }
    }

    pub fn reconcile(
        &self,
        transaction_id: &str,
        expected_adjustment_id: Option<&str>,
        minimum_provider_sequence: u64,
    ) -> Result<ApplyOutcome, PaddleNotificationReconcileError> {
        let claims = self
            .verifier
            .verify_transaction_for_notification(
                transaction_id,
                expected_adjustment_id,
                minimum_provider_sequence,
            )
            .map_err(map_validation)?;
        let account = AccountSubject::parse(&claims.account_binding)
            .map_err(|_| PaddleNotificationReconcileError::Rejected)?;
        let event = admit_approved_direct_checkout_claims(&self.catalog, &account, claims)
            .map_err(map_validation)?;
        self.application
            .lock()
            .map_err(|_| PaddleNotificationReconcileError::Retry)?
            .apply_verified_store_event(event)
            .map_err(map_durable)
    }
}

pub struct PaddleNotificationWorker<T> {
    queue: SqlitePaddleNotificationQueue,
    processor: PaddleNotificationProcessor<T>,
}

impl<T: PaddleTransactionTransport> PaddleNotificationWorker<T> {
    pub fn new(
        queue: SqlitePaddleNotificationQueue,
        processor: PaddleNotificationProcessor<T>,
    ) -> Self {
        Self { queue, processor }
    }

    pub fn start(self) -> Result<PaddleNotificationWorkerHandle, PaddleNotificationWorkerError> {
        let (stop_tx, stop_rx) = mpsc::channel();
        let join = thread::Builder::new()
            .name("superconnect-paddle-notifications".to_owned())
            .spawn(move || self.run(stop_rx))
            .map_err(|_| PaddleNotificationWorkerError::Thread)?;
        Ok(PaddleNotificationWorkerHandle {
            stop: Some(stop_tx),
            join: Some(join),
        })
    }

    fn run(self, stop: mpsc::Receiver<()>) {
        loop {
            if stop.try_recv().is_ok() {
                break;
            }
            let now = match now_unix_seconds() {
                Some(value) => value,
                None => {
                    if wait(&stop, Duration::from_secs(1)) {
                        break;
                    }
                    continue;
                }
            };
            let lease = match self.queue.lease(now, LEASE_SECONDS) {
                Ok(Some(value)) => value,
                Ok(None) => {
                    if wait(&stop, Duration::from_millis(IDLE_POLL_MILLIS)) {
                        break;
                    }
                    continue;
                }
                Err(_) => {
                    if wait(&stop, Duration::from_secs(1)) {
                        break;
                    }
                    continue;
                }
            };
            let result = self.processor.reconcile(
                lease.transaction_id(),
                lease.adjustment_id(),
                lease.required_provider_sequence(),
            );
            let now = now_unix_seconds().unwrap_or(now);
            match result {
                Ok(_) => {
                    let _ = self.queue.complete(&lease, now);
                }
                Err(PaddleNotificationReconcileError::Rejected) => {
                    let _ = self.queue.dead_letter(&lease, now);
                }
                Err(PaddleNotificationReconcileError::Retry) => {
                    let _ = self.queue.retry(&lease, now, retry_delay(lease.attempts()));
                }
            }
        }
    }
}

pub struct PaddleNotificationWorkerHandle {
    stop: Option<mpsc::Sender<()>>,
    join: Option<JoinHandle<()>>,
}

impl PaddleNotificationWorkerHandle {
    pub fn shutdown_and_join(mut self) -> Result<(), PaddleNotificationWorkerError> {
        self.stop
            .take()
            .ok_or(PaddleNotificationWorkerError::Thread)?
            .send(())
            .map_err(|_| PaddleNotificationWorkerError::Thread)?;
        self.join
            .take()
            .ok_or(PaddleNotificationWorkerError::Thread)?
            .join()
            .map_err(|_| PaddleNotificationWorkerError::Thread)
    }
}

impl Drop for PaddleNotificationWorkerHandle {
    fn drop(&mut self) {
        if let Some(stop) = self.stop.take() {
            let _ = stop.send(());
        }
        if let Some(join) = self.join.take() {
            let _ = join.join();
        }
    }
}

fn retry_delay(attempts: u32) -> u64 {
    5_u64
        .saturating_mul(1_u64 << attempts.saturating_sub(1).min(6))
        .min(MAX_RETRY_SECONDS)
}

fn wait(stop: &mpsc::Receiver<()>, duration: Duration) -> bool {
    matches!(
        stop.recv_timeout(duration),
        Ok(()) | Err(mpsc::RecvTimeoutError::Disconnected)
    )
}

fn now_unix_seconds() -> Option<u64> {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .ok()
        .map(|value| value.as_secs())
        .filter(|value| *value > 0)
}

fn map_validation(error: StoreValidationError) -> PaddleNotificationReconcileError {
    match error {
        StoreValidationError::Unavailable
        | StoreValidationError::Authority
        | StoreValidationError::State => PaddleNotificationReconcileError::Retry,
        _ => PaddleNotificationReconcileError::Rejected,
    }
}

fn map_durable(error: DurableLicenseError) -> PaddleNotificationReconcileError {
    match error {
        DurableLicenseError::Store(_) | DurableLicenseError::State => {
            PaddleNotificationReconcileError::Retry
        }
        DurableLicenseError::Application(LicenseApiError::Domain(
            ApplyError::Sequence | ApplyError::SequenceConflict | ApplyError::Time,
        )) => PaddleNotificationReconcileError::Retry,
        DurableLicenseError::Application(_) => PaddleNotificationReconcileError::Rejected,
    }
}
