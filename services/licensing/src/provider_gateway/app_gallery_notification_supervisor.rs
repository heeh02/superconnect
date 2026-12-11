//! Supervised lifecycle for the blocking AppGallery latest-order notification worker.

use super::{
    AppGalleryNotificationAccountResolver, AppGalleryNotificationEventSink,
    AppGalleryNotificationQueueError, AppGalleryNotificationRefreshGateway,
    AppGalleryNotificationWorker, AppGalleryNotificationWorkerOutcome,
    SqliteAppGalleryNotificationQueue,
};
use crate::http_server::{ClockError, UnixClock};
use crate::store_validation::AppGalleryOrderVerifier;
use std::sync::{Arc, Condvar, Mutex};
use std::thread::{self, JoinHandle};
use std::time::Duration;

const MAX_IDLE_POLL_SECONDS: u64 = 5 * 60;
const NOTIFICATION_THREAD_NAME: &str = "sc-appgallery-notification";

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AppGalleryNotificationSupervisorConfigurationError {
    IdlePoll,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct AppGalleryNotificationSupervisorConfig {
    idle_poll_seconds: u64,
}

impl AppGalleryNotificationSupervisorConfig {
    pub fn new(
        idle_poll_seconds: u64,
    ) -> Result<Self, AppGalleryNotificationSupervisorConfigurationError> {
        if !(1..=MAX_IDLE_POLL_SECONDS).contains(&idle_poll_seconds) {
            return Err(AppGalleryNotificationSupervisorConfigurationError::IdlePoll);
        }
        Ok(Self { idle_poll_seconds })
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AppGalleryNotificationSupervisorError {
    ClockUnavailable,
    ClockRegression,
    Queue(AppGalleryNotificationQueueError),
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct AppGalleryNotificationSupervisorReport {
    processed: u64,
    applied: u64,
    retried: u64,
    dead_lettered: u64,
}

impl AppGalleryNotificationSupervisorReport {
    pub fn processed(&self) -> u64 {
        self.processed
    }

    pub fn applied(&self) -> u64 {
        self.applied
    }

    pub fn retried(&self) -> u64 {
        self.retried
    }

    pub fn dead_lettered(&self) -> u64 {
        self.dead_lettered
    }

    fn record(&mut self, outcome: AppGalleryNotificationWorkerOutcome) {
        self.processed = self.processed.saturating_add(1);
        match outcome {
            AppGalleryNotificationWorkerOutcome::Idle => {}
            AppGalleryNotificationWorkerOutcome::Applied { .. } => {
                self.applied = self.applied.saturating_add(1);
            }
            AppGalleryNotificationWorkerOutcome::Retried { .. } => {
                self.retried = self.retried.saturating_add(1);
            }
            AppGalleryNotificationWorkerOutcome::DeadLettered { .. } => {
                self.dead_lettered = self.dead_lettered.saturating_add(1);
            }
        }
    }
}

pub trait AppGalleryNotificationProcess {
    fn process_next(
        &mut self,
        now_unix_seconds: u64,
    ) -> Result<AppGalleryNotificationWorkerOutcome, AppGalleryNotificationQueueError>;
}

pub trait AppGalleryNotificationSupervisorControl: Send + Sync + 'static {
    fn shutdown_requested(&self) -> bool;

    /// Wait for up to `seconds`; return true when shutdown was requested.
    fn wait_for_shutdown(&self, seconds: u64) -> bool;
}

pub struct AppGalleryNotificationSupervisor<C, K> {
    configuration: AppGalleryNotificationSupervisorConfig,
    clock: C,
    control: K,
}

impl<C: UnixClock, K: AppGalleryNotificationSupervisorControl>
    AppGalleryNotificationSupervisor<C, K>
{
    pub fn new(
        configuration: AppGalleryNotificationSupervisorConfig,
        clock: C,
        control: K,
    ) -> Self {
        Self {
            configuration,
            clock,
            control,
        }
    }

    pub fn control(&self) -> &K {
        &self.control
    }

    /// Run on one deployment-owned blocking thread. Shutdown never detaches an in-flight provider
    /// or SQLite operation: the current step completes, then the next loop fence observes shutdown.
    pub fn run(
        &self,
        process: &mut impl AppGalleryNotificationProcess,
    ) -> Result<AppGalleryNotificationSupervisorReport, AppGalleryNotificationSupervisorError> {
        let mut report = AppGalleryNotificationSupervisorReport::default();
        let mut last_now = None;
        loop {
            if self.control.shutdown_requested() {
                return Ok(report);
            }
            let now = self.clock.now_unix_seconds().map_err(map_clock_error)?;
            if now == 0 {
                return Err(AppGalleryNotificationSupervisorError::ClockUnavailable);
            }
            if last_now.is_some_and(|previous| now < previous) {
                return Err(AppGalleryNotificationSupervisorError::ClockRegression);
            }
            last_now = Some(now);
            let outcome = process
                .process_next(now)
                .map_err(AppGalleryNotificationSupervisorError::Queue)?;
            report.record(outcome);
            if outcome == AppGalleryNotificationWorkerOutcome::Idle
                && self
                    .control
                    .wait_for_shutdown(self.configuration.idle_poll_seconds)
            {
                return Ok(report);
            }
        }
    }
}

fn map_clock_error(_error: ClockError) -> AppGalleryNotificationSupervisorError {
    AppGalleryNotificationSupervisorError::ClockUnavailable
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AppGalleryNotificationThreadError {
    Spawn(std::io::ErrorKind),
    Supervisor(AppGalleryNotificationSupervisorError),
    WorkerPanicked,
}

pub struct AppGalleryNotificationThreadHandle {
    shutdown: AppGalleryNotificationShutdown,
    join: Option<
        JoinHandle<
            Result<AppGalleryNotificationSupervisorReport, AppGalleryNotificationSupervisorError>,
        >,
    >,
}

impl AppGalleryNotificationThreadHandle {
    pub fn start<C, P>(
        configuration: AppGalleryNotificationSupervisorConfig,
        clock: C,
        mut process: P,
    ) -> Result<Self, AppGalleryNotificationThreadError>
    where
        C: UnixClock,
        P: AppGalleryNotificationProcess + Send + 'static,
    {
        let shutdown = AppGalleryNotificationShutdown::default();
        let worker_shutdown = shutdown.clone();
        let join = thread::Builder::new()
            .name(NOTIFICATION_THREAD_NAME.to_owned())
            .spawn(move || {
                AppGalleryNotificationSupervisor::new(configuration, clock, worker_shutdown)
                    .run(&mut process)
            })
            .map_err(|error| AppGalleryNotificationThreadError::Spawn(error.kind()))?;
        Ok(Self {
            shutdown,
            join: Some(join),
        })
    }

    pub fn request_shutdown(&self) {
        self.shutdown.request_shutdown();
    }

    pub fn shutdown_signal(&self) -> AppGalleryNotificationShutdown {
        self.shutdown.clone()
    }

    pub fn join(
        mut self,
    ) -> Result<AppGalleryNotificationSupervisorReport, AppGalleryNotificationThreadError> {
        self.join_inner()
    }

    pub fn shutdown_and_join(
        mut self,
    ) -> Result<AppGalleryNotificationSupervisorReport, AppGalleryNotificationThreadError> {
        self.shutdown.request_shutdown();
        self.join_inner()
    }

    fn join_inner(
        &mut self,
    ) -> Result<AppGalleryNotificationSupervisorReport, AppGalleryNotificationThreadError> {
        let Some(join) = self.join.take() else {
            return Err(AppGalleryNotificationThreadError::WorkerPanicked);
        };
        match join.join() {
            Ok(Ok(report)) => Ok(report),
            Ok(Err(error)) => Err(AppGalleryNotificationThreadError::Supervisor(error)),
            Err(_) => Err(AppGalleryNotificationThreadError::WorkerPanicked),
        }
    }
}

impl Drop for AppGalleryNotificationThreadHandle {
    fn drop(&mut self) {
        self.shutdown.request_shutdown();
        if let Some(join) = self.join.take() {
            let _ = join.join();
        }
    }
}

#[derive(Clone, Default)]
pub struct AppGalleryNotificationShutdown {
    inner: Arc<(Mutex<bool>, Condvar)>,
}

impl AppGalleryNotificationShutdown {
    pub fn request_shutdown(&self) {
        let (lock, wake) = &*self.inner;
        match lock.lock() {
            Ok(mut requested) => {
                *requested = true;
                wake.notify_all();
            }
            Err(_) => wake.notify_all(),
        }
    }
}

impl AppGalleryNotificationSupervisorControl for AppGalleryNotificationShutdown {
    fn shutdown_requested(&self) -> bool {
        let (lock, _) = &*self.inner;
        lock.lock().map_or(true, |requested| *requested)
    }

    fn wait_for_shutdown(&self, seconds: u64) -> bool {
        let (lock, wake) = &*self.inner;
        let Ok(requested) = lock.lock() else {
            return true;
        };
        if *requested {
            return true;
        }
        wake.wait_timeout(requested, Duration::from_secs(seconds))
            .map_or(true, |(requested, _)| *requested)
    }
}

pub struct AppGalleryNotificationProcessor<V, R, S> {
    worker: AppGalleryNotificationWorker,
    queue: SqliteAppGalleryNotificationQueue,
    gateway: AppGalleryNotificationRefreshGateway<V, R>,
    sink: S,
}

impl<V, R, S> AppGalleryNotificationProcessor<V, R, S> {
    pub fn new(
        worker: AppGalleryNotificationWorker,
        queue: SqliteAppGalleryNotificationQueue,
        gateway: AppGalleryNotificationRefreshGateway<V, R>,
        sink: S,
    ) -> Self {
        Self {
            worker,
            queue,
            gateway,
            sink,
        }
    }
}

impl<V, R, S> AppGalleryNotificationProcess for AppGalleryNotificationProcessor<V, R, S>
where
    V: AppGalleryOrderVerifier,
    R: AppGalleryNotificationAccountResolver,
    S: AppGalleryNotificationEventSink,
{
    fn process_next(
        &mut self,
        now_unix_seconds: u64,
    ) -> Result<AppGalleryNotificationWorkerOutcome, AppGalleryNotificationQueueError> {
        self.worker.process_next(
            &mut self.queue,
            &self.gateway,
            &mut self.sink,
            now_unix_seconds,
        )
    }
}
