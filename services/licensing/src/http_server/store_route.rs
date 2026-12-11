use super::{
    authorize_rate, error_response, json_content_type, json_response, map_api, map_durable,
    HttpError, HttpState, UnixClock,
};
use crate::api::{
    AuthenticatedAccount, StoreGatewayError, StoreReferenceRequest, StoreReferenceResponse,
};
use crate::entropy::SecureEntropy;
use crate::persistence::LicenseStateStore;
use axum::body::Bytes;
use axum::extract::State;
use axum::http::{HeaderMap, StatusCode};
use axum::response::Response;
use axum::Extension;
use zeroize::Zeroize;

pub(super) async fn store_reference<S, E, C>(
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
    let mut body = match body.try_into_mut() {
        Ok(value) => value,
        Err(value) => value.as_ref().into(),
    };
    let decoded = StoreReferenceRequest::decode(&body);
    body.as_mut().zeroize();
    let request = match decoded {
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
        let gateway = inner.store_gateway.as_ref().ok_or(HttpError::Unavailable)?;
        let event = gateway
            .verify(&principal, &request)
            .map_err(map_store_gateway)?;
        let completed_at = inner
            .clock
            .now_unix_seconds()
            .map_err(|_| HttpError::Unavailable)?
            .max(now);
        let outcome = inner
            .application
            .lock()
            .map_err(|_| HttpError::Unavailable)?
            .apply_verified_store_event_for_restore(&principal, event)
            .map_err(map_durable)?;
        StoreReferenceResponse::new(outcome, completed_at)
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

fn map_store_gateway(error: StoreGatewayError) -> HttpError {
    match error {
        StoreGatewayError::Input => HttpError::Input,
        StoreGatewayError::Rejected => HttpError::Forbidden,
        StoreGatewayError::Unavailable => HttpError::Unavailable,
    }
}
