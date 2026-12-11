//! Public Paddle notification ingress: verify exact bytes and durably enqueue before HTTP 200.

use super::{
    PaddleNotificationError, PaddleNotificationQueueError, PaddleNotificationVerifier,
    SqlitePaddleNotificationQueue,
};
use crate::http_server::UnixClock;
use axum::body::{Body, Bytes};
use axum::extract::{DefaultBodyLimit, State};
use axum::http::{header, HeaderMap, HeaderValue, Request, StatusCode};
use axum::middleware::{self, Next};
use axum::response::Response;
use axum::routing::post;
use axum::Router;
use std::sync::Arc;
use tokio::sync::Semaphore;
use zeroize::Zeroize;

pub const PADDLE_NOTIFICATION_PATH: &str = "/v1/provider/paddle/notifications";
const REQUEST_LIMIT_BYTES: usize = 64 * 1024;
const PADDLE_SIGNATURE: &str = "paddle-signature";

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PaddleNotificationHttpConfigurationError {
    InvalidConcurrency,
}

struct PaddleNotificationHttpInner<C> {
    verifier: PaddleNotificationVerifier,
    queue: SqlitePaddleNotificationQueue,
    clock: C,
    blocking_slots: Arc<Semaphore>,
}

struct PaddleNotificationHttpState<C> {
    inner: Arc<PaddleNotificationHttpInner<C>>,
}

impl<C> Clone for PaddleNotificationHttpState<C> {
    fn clone(&self) -> Self {
        Self {
            inner: self.inner.clone(),
        }
    }
}

pub struct PaddleNotificationHttpService<C> {
    state: PaddleNotificationHttpState<C>,
}

impl<C: UnixClock> PaddleNotificationHttpService<C> {
    pub fn new(
        verifier: PaddleNotificationVerifier,
        queue: SqlitePaddleNotificationQueue,
        clock: C,
        maximum_blocking_operations: usize,
    ) -> Result<Self, PaddleNotificationHttpConfigurationError> {
        if !(1..=64).contains(&maximum_blocking_operations) {
            return Err(PaddleNotificationHttpConfigurationError::InvalidConcurrency);
        }
        Ok(Self {
            state: PaddleNotificationHttpState {
                inner: Arc::new(PaddleNotificationHttpInner {
                    verifier,
                    queue,
                    clock,
                    blocking_slots: Arc::new(Semaphore::new(maximum_blocking_operations)),
                }),
            },
        })
    }

    pub fn router(self) -> Router {
        Router::new()
            .route(PADDLE_NOTIFICATION_PATH, post(receive_notification::<C>))
            .layer(DefaultBodyLimit::max(REQUEST_LIMIT_BYTES))
            .layer(middleware::from_fn(security_headers))
            .with_state(self.state)
    }
}

async fn receive_notification<C: UnixClock>(
    State(state): State<PaddleNotificationHttpState<C>>,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    if !is_json_content_type(&headers) || body.is_empty() || body.len() > REQUEST_LIMIT_BYTES {
        return response(StatusCode::BAD_REQUEST);
    }
    let signatures = headers.get_all(PADDLE_SIGNATURE);
    if signatures.iter().count() != 1 {
        return response(StatusCode::BAD_REQUEST);
    }
    let Ok(signature) = signatures.iter().next().unwrap().to_str() else {
        return response(StatusCode::BAD_REQUEST);
    };
    let signature = signature.to_owned();
    let now = match state.inner.clock.now_unix_seconds() {
        Ok(value) if value > 0 => value,
        _ => return response(StatusCode::SERVICE_UNAVAILABLE),
    };
    let permit = match state.inner.blocking_slots.clone().try_acquire_owned() {
        Ok(value) => value,
        Err(_) => return response(StatusCode::SERVICE_UNAVAILABLE),
    };
    let inner = state.inner.clone();
    let mut body = match body.try_into_mut() {
        Ok(value) => value,
        Err(value) => value.as_ref().into(),
    };
    let result = tokio::task::spawn_blocking(move || {
        let _permit = permit;
        let result = (|| {
            let trigger = inner
                .verifier
                .verify(&signature, &body, now)
                .map_err(IngressError::Validation)?;
            inner
                .queue
                .enqueue(&trigger, now)
                .map_err(IngressError::Queue)
        })();
        body.as_mut().zeroize();
        result
    })
    .await;
    match result {
        Ok(Ok(_)) => response(StatusCode::OK),
        Ok(Err(IngressError::Validation(PaddleNotificationError::Rejected))) => {
            response(StatusCode::BAD_REQUEST)
        }
        Ok(Err(IngressError::Queue(PaddleNotificationQueueError::Input))) => {
            response(StatusCode::BAD_REQUEST)
        }
        Ok(Err(IngressError::Queue(PaddleNotificationQueueError::Conflict))) => {
            response(StatusCode::CONFLICT)
        }
        Ok(Err(IngressError::Queue(
            PaddleNotificationQueueError::Unavailable | PaddleNotificationQueueError::Corrupt,
        )))
        | Err(_) => response(StatusCode::SERVICE_UNAVAILABLE),
    }
}

enum IngressError {
    Validation(PaddleNotificationError),
    Queue(PaddleNotificationQueueError),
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
