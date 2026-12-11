use crate::email_activation::{
    EmailActivationError, EmailActivationKey, EmailActivationOwner, EmailCodeDelivery,
    EmailCodeRequest, EmailSessionAuthenticator, EmailSessionRequest,
};
use crate::entropy::SecureEntropy;
use crate::http_server::UnixClock;
use crate::StateStoreError;
use axum::body::{Body, Bytes};
use axum::extract::{DefaultBodyLimit, State};
use axum::http::{header, HeaderMap, HeaderValue, StatusCode};
use axum::middleware::{self, Next};
use axum::response::Response;
use axum::routing::post;
use axum::Router;
use std::path::Path;
use std::sync::{Arc, Mutex};
use tokio::sync::Semaphore;

const REQUEST_LIMIT: usize = 1_024;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum EmailActivationHttpConfigurationError {
    Concurrency,
    StateStore(StateStoreError),
}

struct EmailActivationHttpInner<E, D, C> {
    owner: Mutex<EmailActivationOwner<E, D>>,
    clock: C,
    key: Arc<EmailActivationKey>,
    slots: Arc<Semaphore>,
}

struct EmailActivationHttpState<E, D, C> {
    inner: Arc<EmailActivationHttpInner<E, D, C>>,
}

impl<E, D, C> Clone for EmailActivationHttpState<E, D, C> {
    fn clone(&self) -> Self {
        Self {
            inner: self.inner.clone(),
        }
    }
}

pub struct EmailActivationHttpService<E, D, C> {
    state: EmailActivationHttpState<E, D, C>,
}

impl<E, D, C> EmailActivationHttpService<E, D, C>
where
    E: SecureEntropy + Send + 'static,
    D: EmailCodeDelivery + Send + 'static,
    C: UnixClock + Clone,
{
    pub fn new(
        key: Arc<EmailActivationKey>,
        entropy: E,
        delivery: D,
        clock: C,
        maximum_blocking_operations: usize,
    ) -> Result<Self, EmailActivationHttpConfigurationError> {
        if !(1..=1_024).contains(&maximum_blocking_operations) {
            return Err(EmailActivationHttpConfigurationError::Concurrency);
        }
        Ok(Self::from_owner(
            key.clone(),
            EmailActivationOwner::new(key, entropy, delivery),
            clock,
            maximum_blocking_operations,
        ))
    }

    pub fn new_durable(
        key: Arc<EmailActivationKey>,
        entropy: E,
        delivery: D,
        clock: C,
        maximum_blocking_operations: usize,
        database_path: impl AsRef<Path>,
    ) -> Result<Self, EmailActivationHttpConfigurationError> {
        if !(1..=1_024).contains(&maximum_blocking_operations) {
            return Err(EmailActivationHttpConfigurationError::Concurrency);
        }
        let owner =
            EmailActivationOwner::new_durable(key.clone(), entropy, delivery, database_path)
                .map_err(EmailActivationHttpConfigurationError::StateStore)?;
        Ok(Self::from_owner(
            key,
            owner,
            clock,
            maximum_blocking_operations,
        ))
    }

    fn from_owner(
        key: Arc<EmailActivationKey>,
        owner: EmailActivationOwner<E, D>,
        clock: C,
        maximum_blocking_operations: usize,
    ) -> Self {
        Self {
            state: EmailActivationHttpState {
                inner: Arc::new(EmailActivationHttpInner {
                    owner: Mutex::new(owner),
                    clock,
                    key,
                    slots: Arc::new(Semaphore::new(maximum_blocking_operations)),
                }),
            },
        }
    }

    pub fn authenticator(&self) -> EmailSessionAuthenticator<C> {
        EmailSessionAuthenticator::new(self.state.inner.key.clone(), self.state.inner.clock.clone())
    }

    pub fn router(self) -> Router {
        Router::new()
            .route(
                "/v1/account/email/code",
                post(request_code::<E, D, C>).layer(DefaultBodyLimit::max(REQUEST_LIMIT)),
            )
            .route(
                "/v1/account/email/session",
                post(verify_code::<E, D, C>).layer(DefaultBodyLimit::max(REQUEST_LIMIT)),
            )
            .with_state(self.state)
            .layer(middleware::from_fn(add_security_headers))
    }
}

async fn request_code<E, D, C>(
    State(state): State<EmailActivationHttpState<E, D, C>>,
    headers: HeaderMap,
    body: Bytes,
) -> Response
where
    E: SecureEntropy + Send + 'static,
    D: EmailCodeDelivery + Send + 'static,
    C: UnixClock + Clone,
{
    if !json_content_type(&headers) {
        return error_response(
            StatusCode::UNSUPPORTED_MEDIA_TYPE,
            "email-activation-content-type",
            None,
        );
    }
    let request = match EmailCodeRequest::decode(&body) {
        Ok(value) => value,
        Err(_) => return error_response(StatusCode::BAD_REQUEST, "email-activation-input", None),
    };
    let now = match state.inner.clock.now_unix_seconds() {
        Ok(value) => value,
        Err(_) => {
            return error_response(
                StatusCode::SERVICE_UNAVAILABLE,
                "email-activation-unavailable",
                Some(1),
            )
        }
    };
    let permit = match state.inner.slots.clone().try_acquire_owned() {
        Ok(value) => value,
        Err(_) => {
            return error_response(
                StatusCode::TOO_MANY_REQUESTS,
                "email-activation-busy",
                Some(1),
            )
        }
    };
    let inner = state.inner.clone();
    match tokio::task::spawn_blocking(move || {
        let _permit = permit;
        let dispatch = inner
            .owner
            .lock()
            .map_err(|_| EmailActivationError::Clock)?
            .request_code(request, now)?;
        dispatch
            .response()
            .encode_json()
            .map_err(|_| EmailActivationError::Input)
    })
    .await
    {
        Ok(Ok(body)) => json_response(StatusCode::ACCEPTED, body),
        Ok(Err(error)) => activation_error(error),
        Err(_) => error_response(
            StatusCode::SERVICE_UNAVAILABLE,
            "email-activation-unavailable",
            Some(1),
        ),
    }
}

async fn verify_code<E, D, C>(
    State(state): State<EmailActivationHttpState<E, D, C>>,
    headers: HeaderMap,
    body: Bytes,
) -> Response
where
    E: SecureEntropy + Send + 'static,
    D: EmailCodeDelivery + Send + 'static,
    C: UnixClock + Clone,
{
    if !json_content_type(&headers) {
        return error_response(
            StatusCode::UNSUPPORTED_MEDIA_TYPE,
            "email-activation-content-type",
            None,
        );
    }
    let request = match EmailSessionRequest::decode(&body) {
        Ok(value) => value,
        Err(_) => return error_response(StatusCode::BAD_REQUEST, "email-activation-input", None),
    };
    let now = match state.inner.clock.now_unix_seconds() {
        Ok(value) => value,
        Err(_) => {
            return error_response(
                StatusCode::SERVICE_UNAVAILABLE,
                "email-activation-unavailable",
                Some(1),
            )
        }
    };
    let permit = match state.inner.slots.clone().try_acquire_owned() {
        Ok(value) => value,
        Err(_) => {
            return error_response(
                StatusCode::TOO_MANY_REQUESTS,
                "email-activation-busy",
                Some(1),
            )
        }
    };
    let inner = state.inner.clone();
    match tokio::task::spawn_blocking(move || {
        let _permit = permit;
        inner
            .owner
            .lock()
            .map_err(|_| EmailActivationError::Clock)?
            .verify_code(request, now)?
            .encode_json()
            .map_err(|_| EmailActivationError::Input)
    })
    .await
    {
        Ok(Ok(body)) => json_response(StatusCode::OK, body),
        Ok(Err(error)) => activation_error(error),
        Err(_) => error_response(
            StatusCode::SERVICE_UNAVAILABLE,
            "email-activation-unavailable",
            Some(1),
        ),
    }
}

fn activation_error(error: EmailActivationError) -> Response {
    match error {
        EmailActivationError::Input => {
            error_response(StatusCode::BAD_REQUEST, "email-activation-input", None)
        }
        EmailActivationError::Rejected => {
            error_response(StatusCode::UNAUTHORIZED, "email-activation-rejected", None)
        }
        EmailActivationError::Entropy
        | EmailActivationError::Clock
        | EmailActivationError::Exhausted
        | EmailActivationError::Unavailable => error_response(
            StatusCode::SERVICE_UNAVAILABLE,
            "email-activation-unavailable",
            Some(1),
        ),
    }
}

fn json_response(status: StatusCode, body: Vec<u8>) -> Response {
    let mut response = Response::new(Body::from(body));
    *response.status_mut() = status;
    response.headers_mut().insert(
        header::CONTENT_TYPE,
        HeaderValue::from_static("application/json"),
    );
    response
}

fn error_response(status: StatusCode, code: &str, retry_after: Option<u64>) -> Response {
    let body = format!("{{\"contract\":\"SC-LICENSE-HTTP-ERROR-v1\",\"code\":\"{code}\"}}");
    let mut response = json_response(status, body.into_bytes());
    if let Some(seconds) = retry_after {
        if let Ok(value) = HeaderValue::from_str(&seconds.to_string()) {
            response.headers_mut().insert(header::RETRY_AFTER, value);
        }
    }
    response
}

async fn add_security_headers(request: axum::http::Request<Body>, next: Next) -> Response {
    let mut response = next.run(request).await;
    let headers = response.headers_mut();
    headers.insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    headers.insert(header::PRAGMA, HeaderValue::from_static("no-cache"));
    headers.insert(
        header::X_CONTENT_TYPE_OPTIONS,
        HeaderValue::from_static("nosniff"),
    );
    response
}

fn json_content_type(headers: &HeaderMap) -> bool {
    headers
        .get(header::CONTENT_TYPE)
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.split(';').next())
        .is_some_and(|value| value.trim().eq_ignore_ascii_case("application/json"))
}
