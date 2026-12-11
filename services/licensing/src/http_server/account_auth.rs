use crate::api::AuthenticatedAccount;
use axum::body::Body;
use axum::extract::State;
use axum::http::{header, HeaderMap, HeaderValue, Request, StatusCode};
use axum::middleware::{self, Next};
use axum::response::Response;
use axum::Router;
use std::sync::Arc;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AccountAuthenticationError {
    Missing,
    Rejected,
    Unavailable,
}

/// Verify an external account session and return only a canonical authenticated principal.
/// Implementations own Account Kit, OIDC or equivalent token validation and must not infer an
/// account from request bodies, Store receipts, device identifiers or caller-provided extensions.
pub trait AccountSessionAuthenticator: Send + Sync + 'static {
    fn authenticate(
        &self,
        headers: &HeaderMap,
    ) -> Result<AuthenticatedAccount, AccountAuthenticationError>;
}

pub(super) fn authenticated_router<A: AccountSessionAuthenticator>(
    router: Router,
    authenticator: A,
) -> Router {
    router.layer(middleware::from_fn_with_state(
        Arc::new(authenticator),
        authenticate::<A>,
    ))
}

async fn authenticate<A: AccountSessionAuthenticator>(
    State(authenticator): State<Arc<A>>,
    mut request: Request<Body>,
    next: Next,
) -> Response {
    if request.extensions().get::<AuthenticatedAccount>().is_some() {
        return response(
            StatusCode::INTERNAL_SERVER_ERROR,
            "principal-preinjected",
            None,
        );
    }
    let principal = match authenticator.authenticate(request.headers()) {
        Ok(principal) => principal,
        Err(AccountAuthenticationError::Missing | AccountAuthenticationError::Rejected) => {
            return response(StatusCode::UNAUTHORIZED, "authentication-required", None);
        }
        Err(AccountAuthenticationError::Unavailable) => {
            return response(
                StatusCode::SERVICE_UNAVAILABLE,
                "authentication-unavailable",
                Some(1),
            );
        }
    };
    request.headers_mut().remove(header::AUTHORIZATION);
    request.extensions_mut().insert(principal);
    next.run(request).await
}

fn response(status: StatusCode, code: &str, retry_after: Option<u64>) -> Response {
    let body = format!("{{\"contract\":\"SC-LICENSE-HTTP-ERROR-v1\",\"code\":\"{code}\"}}");
    let mut response = Response::new(Body::from(body));
    *response.status_mut() = status;
    let headers = response.headers_mut();
    headers.insert(
        header::CONTENT_TYPE,
        HeaderValue::from_static("application/json"),
    );
    headers.insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    headers.insert(header::PRAGMA, HeaderValue::from_static("no-cache"));
    headers.insert(
        header::X_CONTENT_TYPE_OPTIONS,
        HeaderValue::from_static("nosniff"),
    );
    headers.insert(header::VARY, HeaderValue::from_static("authorization"));
    if let Some(seconds) = retry_after {
        if let Ok(value) = HeaderValue::from_str(&seconds.to_string()) {
            headers.insert(header::RETRY_AFTER, value);
        }
    }
    response
}
