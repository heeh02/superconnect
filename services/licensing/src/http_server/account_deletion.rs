use super::{
    authorize_rate, error_response, json_content_type, map_durable, HttpError, HttpState, UnixClock,
};
use crate::api::{AccountDeletionRequest, AuthenticatedAccount};
use crate::entropy::SecureEntropy;
use crate::persistence::LicenseStateStore;
use axum::body::{Body, Bytes};
use axum::extract::State;
use axum::http::{HeaderMap, StatusCode};
use axum::response::Response;
use axum::Extension;

pub(super) async fn delete_account<S, E, C>(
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
    if let Err(error) = authorize_rate(&state, &principal) {
        return error_response(error);
    }
    if !json_content_type(&headers) {
        return error_response(HttpError::ContentType);
    }
    if AccountDeletionRequest::decode(&body).is_err() {
        return error_response(HttpError::Input);
    }
    let permit = match state.inner.blocking_slots.clone().try_acquire_owned() {
        Ok(value) => value,
        Err(_) => return error_response(HttpError::Busy),
    };
    let inner = state.inner;
    match tokio::task::spawn_blocking(move || {
        let _permit = permit;
        inner
            .application
            .lock()
            .map_err(|_| HttpError::Unavailable)?
            .delete_account(&principal)
            .map_err(map_durable)
    })
    .await
    {
        Ok(Ok(_)) => {
            let mut response = Response::new(Body::empty());
            *response.status_mut() = StatusCode::NO_CONTENT;
            response
        }
        Ok(Err(error)) => error_response(error),
        Err(_) => error_response(HttpError::Unavailable),
    }
}
