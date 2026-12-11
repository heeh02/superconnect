//! Public AppGallery notification Router: verify and durably enqueue before empty HTTP 200.

use super::{
    AppGalleryNotificationQueueError, AppGalleryNotificationRequest,
    AppGalleryNotificationVerifier, AppGalleryVerifiedNotification,
    SqliteAppGalleryNotificationQueue,
};
use crate::http_server::UnixClock;
use axum::body::{Body, Bytes};
use axum::extract::{DefaultBodyLimit, State};
use axum::http::{header, HeaderMap, HeaderValue, Request, StatusCode};
use axum::middleware::{self, Next};
use axum::response::Response;
use axum::routing::post;
use axum::Router;
use std::sync::{Arc, Mutex};
use tokio::sync::Semaphore;

const NOTIFICATION_PATH: &str = "/v1/provider/appgallery/notifications";
const REQUEST_LIMIT_BYTES: usize = 64 * 1024;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AppGalleryNotificationHttpConfigurationError {
    InvalidConcurrency,
}

struct NotificationHttpInner<C> {
    verifier: AppGalleryNotificationVerifier,
    queue: Mutex<SqliteAppGalleryNotificationQueue>,
    clock: C,
    blocking_slots: Arc<Semaphore>,
}

struct NotificationHttpState<C> {
    inner: Arc<NotificationHttpInner<C>>,
}

impl<C> Clone for NotificationHttpState<C> {
    fn clone(&self) -> Self {
        Self {
            inner: self.inner.clone(),
        }
    }
}

pub struct AppGalleryNotificationHttpService<C> {
    state: NotificationHttpState<C>,
}

impl<C: UnixClock> AppGalleryNotificationHttpService<C> {
    pub fn new(
        verifier: AppGalleryNotificationVerifier,
        queue: SqliteAppGalleryNotificationQueue,
        clock: C,
        maximum_blocking_operations: usize,
    ) -> Result<Self, AppGalleryNotificationHttpConfigurationError> {
        if !(1..=64).contains(&maximum_blocking_operations) {
            return Err(AppGalleryNotificationHttpConfigurationError::InvalidConcurrency);
        }
        Ok(Self {
            state: NotificationHttpState {
                inner: Arc::new(NotificationHttpInner {
                    verifier,
                    queue: Mutex::new(queue),
                    clock,
                    blocking_slots: Arc::new(Semaphore::new(maximum_blocking_operations)),
                }),
            },
        })
    }

    /// Returns a transport-neutral Router. Production still requires HTTPS termination,
    /// connection timeouts and edge-level abuse controls; this crate exposes no plaintext listener.
    pub fn router(self) -> Router {
        Router::new()
            .route(NOTIFICATION_PATH, post(receive_notification::<C>))
            .layer(DefaultBodyLimit::max(REQUEST_LIMIT_BYTES))
            .layer(middleware::from_fn(security_headers))
            .with_state(self.state)
    }
}

async fn receive_notification<C: UnixClock>(
    State(state): State<NotificationHttpState<C>>,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    if !is_json_content_type(&headers) {
        return response(StatusCode::UNSUPPORTED_MEDIA_TYPE);
    }
    if body.is_empty() || body.len() > REQUEST_LIMIT_BYTES {
        return response(StatusCode::BAD_REQUEST);
    }
    let now = match state.inner.clock.now_unix_seconds() {
        Ok(value) if value > 0 => value,
        _ => return response(StatusCode::SERVICE_UNAVAILABLE),
    };
    let permit = match state.inner.blocking_slots.clone().try_acquire_owned() {
        Ok(permit) => permit,
        Err(_) => return response(StatusCode::SERVICE_UNAVAILABLE),
    };
    let inner = state.inner.clone();
    let result = tokio::task::spawn_blocking(move || {
        let _permit = permit;
        let request = AppGalleryNotificationRequest::decode(&body)?;
        match inner.verifier.verify(&request, now)? {
            AppGalleryVerifiedNotification::Test(_) => Ok(()),
            AppGalleryVerifiedNotification::Refresh(trigger) => inner
                .queue
                .lock()
                .map_err(|_| IngressError::Unavailable)?
                .enqueue(&trigger, now)
                .map(|_| ())
                .map_err(IngressError::Queue),
        }
    })
    .await;
    match result {
        Ok(Ok(())) => response(StatusCode::OK),
        Ok(Err(IngressError::Validation(StoreValidationClass::Rejected))) => {
            response(StatusCode::BAD_REQUEST)
        }
        Ok(Err(IngressError::Validation(StoreValidationClass::Unavailable)))
        | Ok(Err(IngressError::Unavailable))
        | Err(_) => response(StatusCode::SERVICE_UNAVAILABLE),
        Ok(Err(IngressError::Queue(AppGalleryNotificationQueueError::Conflict))) => {
            response(StatusCode::CONFLICT)
        }
        Ok(Err(IngressError::Queue(AppGalleryNotificationQueueError::Input))) => {
            response(StatusCode::BAD_REQUEST)
        }
        Ok(Err(IngressError::Queue(
            AppGalleryNotificationQueueError::Unavailable
            | AppGalleryNotificationQueueError::Corrupt,
        ))) => response(StatusCode::SERVICE_UNAVAILABLE),
    }
}

#[derive(Clone, Copy)]
enum StoreValidationClass {
    Rejected,
    Unavailable,
}

enum IngressError {
    Validation(StoreValidationClass),
    Queue(AppGalleryNotificationQueueError),
    Unavailable,
}

impl From<crate::store_validation::StoreValidationError> for IngressError {
    fn from(error: crate::store_validation::StoreValidationError) -> Self {
        Self::Validation(
            if error == crate::store_validation::StoreValidationError::Unavailable {
                StoreValidationClass::Unavailable
            } else {
                StoreValidationClass::Rejected
            },
        )
    }
}

fn is_json_content_type(headers: &HeaderMap) -> bool {
    let values = headers.get_all(header::CONTENT_TYPE);
    values.iter().count() == 1
        && values
            .iter()
            .next()
            .and_then(|value| value.to_str().ok())
            .and_then(|value| value.split(';').next())
            .is_some_and(|value| value.trim().eq_ignore_ascii_case("application/json"))
}

fn response(status: StatusCode) -> Response {
    let mut response = Response::new(Body::empty());
    *response.status_mut() = status;
    response
}

async fn security_headers(request: Request<Body>, next: Next) -> Response {
    let mut response = next.run(request).await;
    response
        .headers_mut()
        .insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    response.headers_mut().insert(
        header::X_CONTENT_TYPE_OPTIONS,
        HeaderValue::from_static("nosniff"),
    );
    response
}
