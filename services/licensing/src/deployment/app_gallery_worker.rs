//! Deployment-owned AppGallery notification worker thread composition.

use super::{
    build_app_gallery_notification_processor, AppGalleryProductionConfiguration,
    AppGalleryProductionError, AppGalleryProductionSecretProvider,
};
use crate::{
    AppGalleryNotificationAccountResolver, AppGalleryNotificationEventSink,
    AppGalleryNotificationSupervisorConfig, AppGalleryNotificationThreadError,
    AppGalleryNotificationThreadHandle, AppGalleryNotificationWorker, UnixClock,
};

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AppGalleryProductionNotificationThreadError {
    Production(AppGalleryProductionError),
    Thread(AppGalleryNotificationThreadError),
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct AppGalleryProductionNotificationWorkerConfig {
    lease_seconds: u64,
    base_retry_seconds: u64,
    supervisor: AppGalleryNotificationSupervisorConfig,
}

impl AppGalleryProductionNotificationWorkerConfig {
    pub fn new(
        lease_seconds: u64,
        base_retry_seconds: u64,
        supervisor: AppGalleryNotificationSupervisorConfig,
    ) -> Result<Self, AppGalleryProductionError> {
        AppGalleryNotificationWorker::new(lease_seconds, base_retry_seconds)
            .map_err(|_| AppGalleryProductionError::Queue)?;
        Ok(Self {
            lease_seconds,
            base_retry_seconds,
            supervisor,
        })
    }
}

pub fn start_app_gallery_notification_worker<C, R, S>(
    configuration: &AppGalleryProductionConfiguration,
    secrets: &impl AppGalleryProductionSecretProvider,
    clock: C,
    resolver: R,
    sink: S,
    worker_configuration: AppGalleryProductionNotificationWorkerConfig,
) -> Result<AppGalleryNotificationThreadHandle, AppGalleryProductionNotificationThreadError>
where
    C: UnixClock + Clone,
    R: AppGalleryNotificationAccountResolver + Send + 'static,
    S: AppGalleryNotificationEventSink + Send + 'static,
{
    let process = build_app_gallery_notification_processor(
        configuration,
        secrets,
        clock.clone(),
        resolver,
        sink,
        worker_configuration.lease_seconds,
        worker_configuration.base_retry_seconds,
    )
    .map_err(AppGalleryProductionNotificationThreadError::Production)?;
    AppGalleryNotificationThreadHandle::start(worker_configuration.supervisor, clock, process)
        .map_err(AppGalleryProductionNotificationThreadError::Thread)
}
