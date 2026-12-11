//! File-backed direct-service composition used by the deployable process.

use crate::{
    build_direct_service, validate_license_https_tls, DirectServiceCompositionError,
    DirectServiceProductionConfiguration, DirectServiceSecretError, DirectServiceSecretFiles,
    LicenseHttpsConfiguration, LicenseHttpsServerError, PaddleNotificationWorker,
    PaddleTransactionHttpTransport,
};
use axum::Router;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum DirectServiceProductionError {
    Secrets(DirectServiceSecretError),
    Composition(DirectServiceCompositionError),
    HttpsServer(LicenseHttpsServerError),
}

pub type DirectServiceBuild = (
    Router,
    LicenseHttpsConfiguration,
    Vec<u8>,
    [u8; 32],
    PaddleNotificationWorker<PaddleTransactionHttpTransport>,
);

/// Load the fixed external secret files, compose the direct service and return its HTTPS
/// configuration plus public evidence. No network request or listener is started here.
pub fn build_direct_service_from_files(
    configuration: &DirectServiceProductionConfiguration,
    secrets: &DirectServiceSecretFiles,
) -> Result<DirectServiceBuild, DirectServiceProductionError> {
    validate_license_https_tls(secrets).map_err(DirectServiceProductionError::HttpsServer)?;
    let email_key = secrets
        .load_email_activation_key()
        .map_err(DirectServiceProductionError::Secrets)?;
    let paddle_credential = secrets
        .load_paddle_credential()
        .map_err(DirectServiceProductionError::Secrets)?;
    let paddle_notification_secret = secrets
        .load_paddle_notification_secret()
        .map_err(DirectServiceProductionError::Secrets)?;
    let resend_credential = secrets
        .load_resend_credential()
        .map_err(DirectServiceProductionError::Secrets)?;
    let issuer = secrets
        .load_license_issuer(configuration.issuer(), configuration.key_id())
        .map_err(DirectServiceProductionError::Secrets)?;
    let (router, verification_key, notification_worker) = build_direct_service(
        configuration.direct_service_configuration(),
        email_key,
        paddle_credential,
        paddle_notification_secret,
        resend_credential,
        issuer,
    )
    .map_err(DirectServiceProductionError::Composition)?;
    let https = configuration.https_configuration();
    Ok((
        router,
        https,
        verification_key,
        *configuration.configuration_sha256(),
        notification_worker,
    ))
}
