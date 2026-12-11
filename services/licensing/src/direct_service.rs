//! Direct-checkout production composition for the email-account and license HTTP routes.

use crate::{
    DirectCheckoutStoreEventGateway, DurableLicenseApplication, DurableLicenseError,
    EmailActivationHttpConfigurationError, EmailActivationHttpService, EmailActivationKey,
    HttpConfigurationError, LicenseApiError, LicenseApplication, LicenseHttpService, LicenseIssuer,
    PaddleApiCredential, PaddleConfigurationError, PaddleNotificationHttpService,
    PaddleNotificationProcessor, PaddleNotificationSecret, PaddleNotificationWorker,
    PaddleTransactionHttpTransport, PaddleTransactionTransport, PaddleTransactionVerifier,
    RateLimitConfig, ResendApiCredential, ResendConfigurationError, ResendEmailDelivery,
    ResendEmailHttpTransport, ResendEmailTransport, SqliteLicenseStateStore,
    SqlitePaddleNotificationQueue, StoreProductKind, StoreValidationError, Storefront,
    SystemSecureEntropy, SystemUnixClock, VerifiedCatalogEntry, VerifiedProductCatalog,
};
use axum::Router;
use std::path::PathBuf;
use std::sync::Arc;

const SUPPORTER_PRODUCT_ID: &str = "com.superconnect.commercial.supporter6.v1";
const ALL_DEVICE_PRODUCT_ID: &str = "com.superconnect.commercial.all-device66.v1";

/// Non-secret values required to compose the direct checkout service. Provider credentials,
/// activation keys and the license signing key are injected as already-owned concrete objects.
#[derive(Clone, Debug)]
pub struct DirectServiceConfiguration {
    pub database_path: PathBuf,
    pub allowed_audiences: Vec<String>,
    pub challenge_lifetime_seconds: u64,
    pub rate_limit_maximum_requests: u32,
    pub rate_limit_window_seconds: u64,
    pub license_maximum_blocking_operations: usize,
    pub email_maximum_blocking_operations: usize,
    pub supporter_price_id: String,
    pub all_device_price_id: String,
    pub supporter_price_observation_sha256: [u8; 32],
    pub all_device_price_observation_sha256: [u8; 32],
    pub paddle_client_token: String,
    pub sender_address: String,
    pub sender_name: String,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum DirectServiceCompositionError {
    Paddle(PaddleConfigurationError),
    Resend(ResendConfigurationError),
    Catalog(StoreValidationError),
    Application(LicenseApiError),
    StateStore(crate::StateStoreError),
    Durable(DurableLicenseError),
    EmailHttp(EmailActivationHttpConfigurationError),
    LicenseHttp(HttpConfigurationError),
    PaddleNotifications,
}

/// Compose the production direct-checkout route with fixed Live Paddle and Resend HTTPS effects.
pub fn build_direct_service(
    configuration: DirectServiceConfiguration,
    email_key: Arc<EmailActivationKey>,
    paddle_credential: PaddleApiCredential,
    paddle_notification_secret: PaddleNotificationSecret,
    resend_credential: ResendApiCredential,
    issuer: LicenseIssuer,
) -> Result<
    (
        Router,
        Vec<u8>,
        PaddleNotificationWorker<PaddleTransactionHttpTransport>,
    ),
    DirectServiceCompositionError,
> {
    let paddle_transport = PaddleTransactionHttpTransport::new_live(paddle_credential)
        .map_err(DirectServiceCompositionError::Paddle)?;
    let resend_transport = ResendEmailHttpTransport::new(resend_credential)
        .map_err(DirectServiceCompositionError::Resend)?;
    build_direct_service_with_transports(
        configuration,
        paddle_transport,
        paddle_notification_secret,
        resend_transport,
        email_key,
        issuer,
    )
}

/// Deterministic transport-injection seam for the same composition used by production. Production
/// callers should use [`build_direct_service`], which supplies the fixed HTTPS transports above.
pub fn build_direct_service_with_transports<P, R>(
    configuration: DirectServiceConfiguration,
    paddle_transport: P,
    paddle_notification_secret: PaddleNotificationSecret,
    resend_transport: R,
    email_key: Arc<EmailActivationKey>,
    issuer: LicenseIssuer,
) -> Result<(Router, Vec<u8>, PaddleNotificationWorker<P>), DirectServiceCompositionError>
where
    P: PaddleTransactionTransport,
    R: ResendEmailTransport,
{
    let catalog = direct_catalog(&configuration).map_err(DirectServiceCompositionError::Catalog)?;
    let checkout = crate::direct_checkout_page::router(&configuration);
    let verifier = Arc::new(
        PaddleTransactionVerifier::new(
            paddle_transport,
            email_key.clone(),
            configuration.supporter_price_id.clone(),
            configuration.all_device_price_id.clone(),
        )
        .map_err(DirectServiceCompositionError::Paddle)?,
    );
    let delivery = ResendEmailDelivery::with_transport(
        resend_transport,
        configuration.sender_address,
        configuration.sender_name,
    )
    .map_err(DirectServiceCompositionError::Resend)?;
    let application = LicenseApplication::new(
        issuer,
        configuration.allowed_audiences,
        configuration.challenge_lifetime_seconds,
    )
    .map_err(DirectServiceCompositionError::Application)?;
    let store = SqliteLicenseStateStore::open(&configuration.database_path)
        .map_err(DirectServiceCompositionError::StateStore)?;
    let durable = DurableLicenseApplication::open(application, store)
        .map_err(DirectServiceCompositionError::Durable)?;
    let verification_key = durable.verification_key_sec1();
    let gateway = DirectCheckoutStoreEventGateway::new(catalog.clone(), verifier.clone());
    let rate_limit = RateLimitConfig::new(
        configuration.rate_limit_maximum_requests,
        configuration.rate_limit_window_seconds,
    )
    .map_err(DirectServiceCompositionError::LicenseHttp)?;
    let license = LicenseHttpService::new_with_store_gateway(
        durable,
        SystemSecureEntropy,
        SystemUnixClock,
        rate_limit,
        configuration.license_maximum_blocking_operations,
        gateway,
    )
    .map_err(DirectServiceCompositionError::LicenseHttp)?;
    let application = license.application_owner();
    let notification_queue = SqlitePaddleNotificationQueue::open(&configuration.database_path, 60)
        .map_err(|_| DirectServiceCompositionError::PaddleNotifications)?;
    let notification_http = PaddleNotificationHttpService::new(
        crate::PaddleNotificationVerifier::new(paddle_notification_secret),
        notification_queue.clone(),
        SystemUnixClock,
        8,
    )
    .map_err(|_| DirectServiceCompositionError::PaddleNotifications)?;
    let notification_worker = PaddleNotificationWorker::new(
        notification_queue,
        PaddleNotificationProcessor::new(verifier, catalog, application),
    );
    let email = EmailActivationHttpService::new_durable(
        email_key,
        SystemSecureEntropy,
        delivery,
        SystemUnixClock,
        configuration.email_maximum_blocking_operations,
        &configuration.database_path,
    )
    .map_err(DirectServiceCompositionError::EmailHttp)?;
    let authenticator = email.authenticator();
    Ok((
        checkout.merge(notification_http.router()).merge(
            email
                .router()
                .merge(license.authenticated_router(authenticator)),
        ),
        verification_key,
        notification_worker,
    ))
}

fn direct_catalog(
    configuration: &DirectServiceConfiguration,
) -> Result<VerifiedProductCatalog, StoreValidationError> {
    VerifiedProductCatalog::new([
        VerifiedCatalogEntry {
            storefront: Storefront::ApprovedDirectCheckout,
            product_id: SUPPORTER_PRODUCT_ID.to_owned(),
            offer: crate::Offer::Supporter6,
            kind: StoreProductKind::NonConsumable,
            currency: "CNY".to_owned(),
            price_minor: 600,
            price_observation_sha256: configuration.supporter_price_observation_sha256,
        },
        VerifiedCatalogEntry {
            storefront: Storefront::ApprovedDirectCheckout,
            product_id: ALL_DEVICE_PRODUCT_ID.to_owned(),
            offer: crate::Offer::AllDevice66,
            kind: StoreProductKind::NonConsumable,
            currency: "CNY".to_owned(),
            price_minor: 6600,
            price_observation_sha256: configuration.all_device_price_observation_sha256,
        },
    ])
}
