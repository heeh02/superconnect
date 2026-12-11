use crate::api::{
    AuthenticatedAccount, DeviceChallengeRequest, DeviceProofRequest, LicenseApiError,
    StoreEventGateway,
};
use crate::entropy::{ChallengeMaterialGenerator, EntropyError, SecureEntropy};
use crate::persistence::{
    DurableLicenseApplication, DurableLicenseError, LicenseStateStore, StateStoreError,
};
use crate::proof::ProofError;
use axum::body::{Body, Bytes};
use axum::extract::{DefaultBodyLimit, State};
use axum::http::{header, HeaderMap, HeaderValue, Request, StatusCode};
use axum::middleware::{self, Next};
use axum::response::Response;
use axum::routing::post;
use axum::{Extension, Router};
use std::sync::{Arc, Mutex};
use tokio::sync::Semaphore;

mod account_auth;
mod account_deletion;
mod email_activation;
mod huawei_account;
mod rate_limit;
mod store_route;
pub use account_auth::{AccountAuthenticationError, AccountSessionAuthenticator};
pub use email_activation::{EmailActivationHttpConfigurationError, EmailActivationHttpService};
pub use huawei_account::{
    HuaweiAccountClientId, HuaweiAccountConfigurationError, HuaweiAccountIdTokenAuthenticator,
    HuaweiAccountJwks,
};
use rate_limit::AccountRateLimiter;
pub use rate_limit::{HttpConfigurationError, RateLimitConfig};
use store_route::store_reference;

const CHALLENGE_REQUEST_LIMIT: usize = 1_024;
const PROOF_REQUEST_LIMIT: usize = 4_096;
const STORE_REFERENCE_REQUEST_LIMIT: usize = 8 * 1024;
const ACCOUNT_DELETION_REQUEST_LIMIT: usize = 64;
const MATERIAL_COLLISION_ATTEMPTS: usize = 3;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ClockError {
    Unavailable,
}

pub trait UnixClock: Send + Sync + 'static {
    fn now_unix_seconds(&self) -> Result<u64, ClockError>;
}

#[derive(Clone, Copy, Debug, Default)]
pub struct SystemUnixClock;

impl UnixClock for SystemUnixClock {
    fn now_unix_seconds(&self) -> Result<u64, ClockError> {
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .ok()
            .map(|value| value.as_secs())
            .filter(|value| *value > 0)
            .ok_or(ClockError::Unavailable)
    }
}

struct HttpInner<S, E, C> {
    application: Arc<Mutex<DurableLicenseApplication<S>>>,
    materials: Mutex<ChallengeMaterialGenerator<E>>,
    limiter: Mutex<AccountRateLimiter>,
    blocking_slots: Arc<Semaphore>,
    clock: C,
    store_gateway: Option<Arc<dyn StoreEventGateway>>,
}

struct HttpState<S, E, C> {
    inner: Arc<HttpInner<S, E, C>>,
}

impl<S, E, C> Clone for HttpState<S, E, C> {
    fn clone(&self) -> Self {
        Self {
            inner: self.inner.clone(),
        }
    }
}

pub struct LicenseHttpService<S, E, C> {
    state: HttpState<S, E, C>,
}

impl<S, E, C> LicenseHttpService<S, E, C>
where
    S: LicenseStateStore + Send + 'static,
    E: SecureEntropy + Send + 'static,
    C: UnixClock,
{
    pub fn new(
        application: DurableLicenseApplication<S>,
        entropy: E,
        clock: C,
        rate_limit: RateLimitConfig,
        maximum_blocking_operations: usize,
    ) -> Result<Self, HttpConfigurationError> {
        Self::build(
            application,
            entropy,
            clock,
            rate_limit,
            maximum_blocking_operations,
            None,
        )
    }

    pub fn new_with_store_gateway(
        application: DurableLicenseApplication<S>,
        entropy: E,
        clock: C,
        rate_limit: RateLimitConfig,
        maximum_blocking_operations: usize,
        store_gateway: impl StoreEventGateway,
    ) -> Result<Self, HttpConfigurationError> {
        Self::build(
            application,
            entropy,
            clock,
            rate_limit,
            maximum_blocking_operations,
            Some(Arc::new(store_gateway)),
        )
    }

    fn build(
        application: DurableLicenseApplication<S>,
        entropy: E,
        clock: C,
        rate_limit: RateLimitConfig,
        maximum_blocking_operations: usize,
        store_gateway: Option<Arc<dyn StoreEventGateway>>,
    ) -> Result<Self, HttpConfigurationError> {
        if !(1..=1_024).contains(&maximum_blocking_operations) {
            return Err(HttpConfigurationError::Concurrency);
        }
        Ok(Self {
            state: HttpState {
                inner: Arc::new(HttpInner {
                    application: Arc::new(Mutex::new(application)),
                    materials: Mutex::new(ChallengeMaterialGenerator::new(entropy)),
                    limiter: Mutex::new(AccountRateLimiter::new(rate_limit)),
                    blocking_slots: Arc::new(Semaphore::new(maximum_blocking_operations)),
                    clock,
                    store_gateway,
                }),
            },
        })
    }

    pub(crate) fn application_owner(&self) -> Arc<Mutex<DurableLicenseApplication<S>>> {
        self.state.inner.application.clone()
    }

    pub fn router(self) -> Router {
        let store_enabled = self.state.inner.store_gateway.is_some();
        let mut router = Router::new()
            .route(
                "/v1/account/delete",
                post(account_deletion::delete_account::<S, E, C>)
                    .layer(DefaultBodyLimit::max(ACCOUNT_DELETION_REQUEST_LIMIT)),
            )
            .route(
                "/v1/device/challenge",
                post(challenge::<S, E, C>).layer(DefaultBodyLimit::max(CHALLENGE_REQUEST_LIMIT)),
            )
            .route(
                "/v1/device/enroll",
                post(enroll::<S, E, C>).layer(DefaultBodyLimit::max(PROOF_REQUEST_LIMIT)),
            )
            .route(
                "/v1/grants/refresh",
                post(refresh::<S, E, C>).layer(DefaultBodyLimit::max(PROOF_REQUEST_LIMIT)),
            );
        if store_enabled {
            router = router.route(
                "/v1/store/verify",
                post(store_reference::<S, E, C>)
                    .layer(DefaultBodyLimit::max(STORE_REFERENCE_REQUEST_LIMIT)),
            );
        }
        router
            .route_layer(middleware::from_fn(require_authenticated_principal))
            .with_state(self.state)
            .layer(middleware::from_fn(add_security_headers))
    }

    /// Production composition entrypoint. The raw `router` remains available for host fixtures and
    /// externally authenticated adapters; production code should inject exactly one verified
    /// account through this middleware rather than pre-populating request extensions.
    pub fn authenticated_router<A: AccountSessionAuthenticator>(self, authenticator: A) -> Router {
        account_auth::authenticated_router(self.router(), authenticator)
    }
}

async fn challenge<S, E, C>(
    State(state): State<HttpState<S, E, C>>,
    Extension(principal): Extension<AuthenticatedAccount>,
    headers: HeaderMap,
    body: Bytes,
) -> Response
where
    S: LicenseStateStore + Send + 'static,
    E: SecureEntropy + Send + 'static,
    C: UnixClock,
{
    let now = match authorize_rate(&state, &principal) {
        Ok(value) => value,
        Err(error) => return error_response(error),
    };
    if !json_content_type(&headers) {
        return error_response(HttpError::ContentType);
    }
    let request = match DeviceChallengeRequest::decode(&body) {
        Ok(value) => value,
        Err(_) => return error_response(HttpError::Input),
    };
    let permit = match state.inner.blocking_slots.clone().try_acquire_owned() {
        Ok(value) => value,
        Err(_) => return error_response(HttpError::Busy),
    };
    let inner = state.inner.clone();
    match tokio::task::spawn_blocking(move || {
        let _permit = permit;
        let mut application = inner
            .application
            .lock()
            .map_err(|_| HttpError::Unavailable)?;
        let mut materials = inner.materials.lock().map_err(|_| HttpError::Unavailable)?;
        for _ in 0..MATERIAL_COLLISION_ATTEMPTS {
            let material = materials.challenge().map_err(map_entropy)?;
            match application.begin_device_proof(&principal, request.clone(), material, now) {
                Err(DurableLicenseError::Application(LicenseApiError::Proof(
                    ProofError::DuplicateChallenge,
                ))) => continue,
                Ok(response) => return response.encode_json().map_err(map_api),
                Err(error) => return Err(map_durable(error)),
            }
        }
        Err(HttpError::Conflict)
    })
    .await
    {
        Ok(Ok(body)) => json_response(StatusCode::OK, body),
        Ok(Err(error)) => error_response(error),
        Err(_) => error_response(HttpError::Unavailable),
    }
}

async fn enroll<S, E, C>(
    State(state): State<HttpState<S, E, C>>,
    Extension(principal): Extension<AuthenticatedAccount>,
    headers: HeaderMap,
    body: Bytes,
) -> Response
where
    S: LicenseStateStore + Send + 'static,
    E: SecureEntropy + Send + 'static,
    C: UnixClock,
{
    let now = match authorize_rate(&state, &principal) {
        Ok(value) => value,
        Err(error) => return error_response(error),
    };
    if !json_content_type(&headers) {
        return error_response(HttpError::ContentType);
    }
    let request = match DeviceProofRequest::decode(&body) {
        Ok(value) => value,
        Err(_) => return error_response(HttpError::Input),
    };
    run_application(state, move |application| {
        application
            .enroll_device(&principal, request, now)
            .map_err(map_durable)?
            .encode_json()
            .map_err(map_api)
    })
    .await
}

async fn refresh<S, E, C>(
    State(state): State<HttpState<S, E, C>>,
    Extension(principal): Extension<AuthenticatedAccount>,
    headers: HeaderMap,
    body: Bytes,
) -> Response
where
    S: LicenseStateStore + Send + 'static,
    E: SecureEntropy + Send + 'static,
    C: UnixClock,
{
    let now = match authorize_rate(&state, &principal) {
        Ok(value) => value,
        Err(error) => return error_response(error),
    };
    if !json_content_type(&headers) {
        return error_response(HttpError::ContentType);
    }
    let request = match DeviceProofRequest::decode(&body) {
        Ok(value) => value,
        Err(_) => return error_response(HttpError::Input),
    };
    let permit = match state.inner.blocking_slots.clone().try_acquire_owned() {
        Ok(value) => value,
        Err(_) => return error_response(HttpError::Busy),
    };
    let inner = state.inner.clone();
    match tokio::task::spawn_blocking(move || {
        let _permit = permit;
        let mut application = inner
            .application
            .lock()
            .map_err(|_| HttpError::Unavailable)?;
        let token_id = inner
            .materials
            .lock()
            .map_err(|_| HttpError::Unavailable)?
            .token_id()
            .map_err(map_entropy)?;
        application
            .refresh_grant(&principal, request, now, &token_id)
            .map_err(map_durable)?
            .encode_json()
            .map_err(map_api)
    })
    .await
    {
        Ok(Ok(body)) => json_response(StatusCode::OK, body),
        Ok(Err(error)) => error_response(error),
        Err(_) => error_response(HttpError::Unavailable),
    }
}

async fn run_application<S, E, C>(
    state: HttpState<S, E, C>,
    operation: impl FnOnce(&mut DurableLicenseApplication<S>) -> Result<Vec<u8>, HttpError>
        + Send
        + 'static,
) -> Response
where
    S: LicenseStateStore + Send + 'static,
    E: SecureEntropy + Send + 'static,
    C: UnixClock,
{
    let inner = state.inner;
    let permit = match inner.blocking_slots.clone().try_acquire_owned() {
        Ok(value) => value,
        Err(_) => return error_response(HttpError::Busy),
    };
    match tokio::task::spawn_blocking(move || {
        let _permit = permit;
        let mut application = inner
            .application
            .lock()
            .map_err(|_| HttpError::Unavailable)?;
        operation(&mut application)
    })
    .await
    {
        Ok(Ok(body)) => json_response(StatusCode::OK, body),
        Ok(Err(error)) => error_response(error),
        Err(_) => error_response(HttpError::Unavailable),
    }
}

fn authorize_rate<S, E, C>(
    state: &HttpState<S, E, C>,
    principal: &AuthenticatedAccount,
) -> Result<u64, HttpError>
where
    C: UnixClock,
{
    let now = state
        .inner
        .clock
        .now_unix_seconds()
        .map_err(|_| HttpError::Unavailable)?;
    state
        .inner
        .limiter
        .lock()
        .map_err(|_| HttpError::Unavailable)?
        .check(principal.subject(), now)
        .map_err(HttpError::RateLimited)?;
    Ok(now)
}

async fn require_authenticated_principal(request: Request<Body>, next: Next) -> Response {
    if request.extensions().get::<AuthenticatedAccount>().is_none() {
        return error_response(HttpError::Unauthorized);
    }
    next.run(request).await
}

async fn add_security_headers(request: Request<Body>, next: Next) -> Response {
    let mut response = next.run(request).await;
    let headers = response.headers_mut();
    headers.insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    headers.insert(header::PRAGMA, HeaderValue::from_static("no-cache"));
    headers.insert(
        header::X_CONTENT_TYPE_OPTIONS,
        HeaderValue::from_static("nosniff"),
    );
    headers.insert(header::VARY, HeaderValue::from_static("authorization"));
    response
}

fn json_content_type(headers: &HeaderMap) -> bool {
    let Some(value) = headers.get(header::CONTENT_TYPE) else {
        return false;
    };
    let Ok(value) = value.to_str() else {
        return false;
    };
    value.eq_ignore_ascii_case("application/json")
        || value.eq_ignore_ascii_case("application/json; charset=utf-8")
}

#[derive(Clone, Copy)]
enum HttpError {
    Unauthorized,
    Input,
    ContentType,
    Forbidden,
    Conflict,
    RateLimited(u64),
    Busy,
    Unavailable,
}

fn map_entropy(_error: EntropyError) -> HttpError {
    HttpError::Unavailable
}

fn map_api(error: LicenseApiError) -> HttpError {
    match error {
        LicenseApiError::Input | LicenseApiError::Time => HttpError::Input,
        LicenseApiError::Proof(_) | LicenseApiError::Domain(_) => HttpError::Forbidden,
        LicenseApiError::Serialization => HttpError::Unavailable,
    }
}

fn map_durable(error: DurableLicenseError) -> HttpError {
    match error {
        DurableLicenseError::Application(error) => map_api(error),
        DurableLicenseError::Store(StateStoreError::Conflict) => HttpError::Conflict,
        DurableLicenseError::Store(_) | DurableLicenseError::State => HttpError::Unavailable,
    }
}

fn error_response(error: HttpError) -> Response {
    let (status, code, retry_after) = match error {
        HttpError::Unauthorized => (StatusCode::UNAUTHORIZED, "authentication-required", None),
        HttpError::Input => (StatusCode::BAD_REQUEST, "invalid-request", None),
        HttpError::ContentType => (StatusCode::UNSUPPORTED_MEDIA_TYPE, "json-required", None),
        HttpError::Forbidden => (StatusCode::FORBIDDEN, "proof-or-grant-rejected", None),
        HttpError::Conflict => (StatusCode::CONFLICT, "state-conflict", None),
        HttpError::RateLimited(seconds) => {
            (StatusCode::TOO_MANY_REQUESTS, "rate-limited", Some(seconds))
        }
        HttpError::Busy => (StatusCode::SERVICE_UNAVAILABLE, "service-busy", Some(1)),
        HttpError::Unavailable => (StatusCode::SERVICE_UNAVAILABLE, "service-unavailable", None),
    };
    let body =
        format!("{{\"contract\":\"SC-LICENSE-HTTP-ERROR-v1\",\"code\":\"{code}\"}}").into_bytes();
    let mut response = json_response(status, body);
    if let Some(seconds) = retry_after {
        if let Ok(value) = HeaderValue::from_str(&seconds.to_string()) {
            response.headers_mut().insert(header::RETRY_AFTER, value);
        }
    }
    response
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
