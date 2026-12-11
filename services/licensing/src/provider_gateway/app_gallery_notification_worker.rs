//! Latest-order authority worker for durable AppGallery notification refresh triggers.

use super::{
    AppGalleryNotificationQueueError, AppGalleryOrderRefreshTrigger,
    SqliteAppGalleryNotificationQueue,
};
use crate::api::AuthenticatedAccount;
use crate::domain::{ApplyOutcome, VerifiedStoreEvent};
use crate::persistence::{
    DurableLicenseApplication, DurableLicenseError, LicenseStateStore, StateStoreError,
};
use crate::store_validation::{
    admit_app_gallery_claims, AppGalleryOrderQuery, AppGalleryOrderReference,
    AppGalleryOrderVerifier, StoreValidationError, VerifiedProductCatalog,
};

const MAX_RETRY_SECONDS: u64 = 24 * 60 * 60;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AppGalleryNotificationAccountResolverError {
    Rejected,
    Unavailable,
}

/// Resolve a provider-signed `developerPayload` to an authenticated account. Implementations must
/// not infer an account from notification metadata, a package identity or a client request.
pub trait AppGalleryNotificationAccountResolver: Send + Sync + 'static {
    fn resolve_signed_binding(
        &self,
        signed_account_binding: &str,
    ) -> Result<AuthenticatedAccount, AppGalleryNotificationAccountResolverError>;
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AppGalleryNotificationRefreshError {
    Rejected,
    Retryable,
}

pub struct AppGalleryNotificationRefreshGateway<V, R> {
    verifier: V,
    resolver: R,
    catalog: VerifiedProductCatalog,
}

impl<V, R> AppGalleryNotificationRefreshGateway<V, R>
where
    V: AppGalleryOrderVerifier,
    R: AppGalleryNotificationAccountResolver,
{
    pub fn new(verifier: V, resolver: R, catalog: VerifiedProductCatalog) -> Self {
        Self {
            verifier,
            resolver,
            catalog,
        }
    }

    pub fn verify_trigger(
        &self,
        trigger: &AppGalleryOrderRefreshTrigger,
    ) -> Result<VerifiedStoreEvent, AppGalleryNotificationRefreshError> {
        let query = AppGalleryOrderQuery {
            application: trigger.application(),
            purchase_order_id: trigger.purchase_order_id(),
            purchase_token: trigger.purchase_token(),
        };
        let claims = self
            .verifier
            .verify_order(&query)
            .map_err(map_validation_error)?;
        if claims.application != query.application
            || claims.purchase_order_id != query.purchase_order_id
            || claims.purchase_token != query.purchase_token
        {
            return Err(AppGalleryNotificationRefreshError::Rejected);
        }
        let principal = self
            .resolver
            .resolve_signed_binding(&claims.account_binding)
            .map_err(|error| match error {
                AppGalleryNotificationAccountResolverError::Rejected => {
                    AppGalleryNotificationRefreshError::Rejected
                }
                AppGalleryNotificationAccountResolverError::Unavailable => {
                    AppGalleryNotificationRefreshError::Retryable
                }
            })?;
        let reference = AppGalleryOrderReference {
            application: claims.application,
            purchase_order_id: claims.purchase_order_id.clone(),
            purchase_token: claims.purchase_token.clone(),
            product_id: claims.product_id.clone(),
            expected_account_binding: claims.account_binding.clone(),
        };
        admit_app_gallery_claims(claims, &self.catalog, &principal, &reference)
            .map_err(map_validation_error)
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AppGalleryNotificationEventSinkError {
    Rejected,
    Unavailable,
}

/// The sink must apply a verified event atomically or return an error without committing it.
pub trait AppGalleryNotificationEventSink {
    fn apply_notification_event(
        &mut self,
        event: VerifiedStoreEvent,
    ) -> Result<ApplyOutcome, AppGalleryNotificationEventSinkError>;
}

impl<S: LicenseStateStore> AppGalleryNotificationEventSink for DurableLicenseApplication<S> {
    fn apply_notification_event(
        &mut self,
        event: VerifiedStoreEvent,
    ) -> Result<ApplyOutcome, AppGalleryNotificationEventSinkError> {
        self.apply_verified_store_event(event)
            .map_err(|error| match error {
                DurableLicenseError::Store(
                    StateStoreError::Unavailable | StateStoreError::Conflict,
                ) => AppGalleryNotificationEventSinkError::Unavailable,
                DurableLicenseError::Application(_)
                | DurableLicenseError::State
                | DurableLicenseError::Store(
                    StateStoreError::Input
                    | StateStoreError::Corrupt
                    | StateStoreError::RevisionExhausted,
                ) => AppGalleryNotificationEventSinkError::Rejected,
            })
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AppGalleryNotificationWorkerOutcome {
    Idle,
    Applied { changed: bool },
    Retried { attempts: u32, delay_seconds: u64 },
    DeadLettered { attempts: u32 },
}

pub struct AppGalleryNotificationWorker {
    lease_seconds: u64,
    base_retry_seconds: u64,
}

impl AppGalleryNotificationWorker {
    pub fn new(
        lease_seconds: u64,
        base_retry_seconds: u64,
    ) -> Result<Self, AppGalleryNotificationQueueError> {
        if lease_seconds == 0
            || lease_seconds > 10 * 60
            || base_retry_seconds == 0
            || base_retry_seconds > MAX_RETRY_SECONDS
        {
            return Err(AppGalleryNotificationQueueError::Input);
        }
        Ok(Self {
            lease_seconds,
            base_retry_seconds,
        })
    }

    pub fn process_next<V, R, S>(
        &self,
        queue: &mut SqliteAppGalleryNotificationQueue,
        gateway: &AppGalleryNotificationRefreshGateway<V, R>,
        sink: &mut S,
        now_unix_seconds: u64,
    ) -> Result<AppGalleryNotificationWorkerOutcome, AppGalleryNotificationQueueError>
    where
        V: AppGalleryOrderVerifier,
        R: AppGalleryNotificationAccountResolver,
        S: AppGalleryNotificationEventSink,
    {
        let Some(lease) = queue.lease_next(now_unix_seconds, self.lease_seconds)? else {
            return Ok(AppGalleryNotificationWorkerOutcome::Idle);
        };
        let attempts = lease.attempts();
        let event = match gateway.verify_trigger(lease.trigger()) {
            Ok(event) => event,
            Err(AppGalleryNotificationRefreshError::Retryable) => {
                let delay_seconds = self.retry_delay(attempts);
                queue.retry(lease, now_unix_seconds, delay_seconds)?;
                return Ok(AppGalleryNotificationWorkerOutcome::Retried {
                    attempts,
                    delay_seconds,
                });
            }
            Err(AppGalleryNotificationRefreshError::Rejected) => {
                queue.dead_letter(lease, now_unix_seconds)?;
                return Ok(AppGalleryNotificationWorkerOutcome::DeadLettered { attempts });
            }
        };
        match sink.apply_notification_event(event) {
            Ok(outcome) => {
                queue.acknowledge(lease, now_unix_seconds)?;
                Ok(AppGalleryNotificationWorkerOutcome::Applied {
                    changed: outcome.changed,
                })
            }
            Err(AppGalleryNotificationEventSinkError::Unavailable) => {
                let delay_seconds = self.retry_delay(attempts);
                queue.retry(lease, now_unix_seconds, delay_seconds)?;
                Ok(AppGalleryNotificationWorkerOutcome::Retried {
                    attempts,
                    delay_seconds,
                })
            }
            Err(AppGalleryNotificationEventSinkError::Rejected) => {
                queue.dead_letter(lease, now_unix_seconds)?;
                Ok(AppGalleryNotificationWorkerOutcome::DeadLettered { attempts })
            }
        }
    }

    fn retry_delay(&self, attempts: u32) -> u64 {
        let shift = attempts.saturating_sub(1).min(31);
        self.base_retry_seconds
            .saturating_mul(1_u64 << shift)
            .min(MAX_RETRY_SECONDS)
    }
}

fn map_validation_error(error: StoreValidationError) -> AppGalleryNotificationRefreshError {
    match error {
        StoreValidationError::Unavailable => AppGalleryNotificationRefreshError::Retryable,
        StoreValidationError::Identifier
        | StoreValidationError::Catalog
        | StoreValidationError::Environment
        | StoreValidationError::Application
        | StoreValidationError::AccountBinding
        | StoreValidationError::Product
        | StoreValidationError::ProductKind
        | StoreValidationError::Currency
        | StoreValidationError::Price
        | StoreValidationError::Time
        | StoreValidationError::State
        | StoreValidationError::Authority => AppGalleryNotificationRefreshError::Rejected,
    }
}
