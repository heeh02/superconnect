//! Fail-closed AppGallery production composition with externally owned secret material.

mod app_gallery_worker;
mod https_server;
mod huawei_account_jwks;
mod huawei_cloud_csms;
pub use app_gallery_worker::{
    start_app_gallery_notification_worker, AppGalleryProductionNotificationThreadError,
    AppGalleryProductionNotificationWorkerConfig,
};
pub use https_server::{
    start_license_https_server, validate_license_https_tls, LicenseHttpsConfiguration,
    LicenseHttpsConfigurationError, LicenseHttpsSecretError, LicenseHttpsServerError,
    LicenseHttpsServerHandle, LicenseHttpsShutdownReport, LicenseHttpsTlsSecretProvider,
};
pub use huawei_account_jwks::{
    start_huawei_account_authentication, HuaweiAccountAuthenticationRuntime,
    HuaweiAccountAuthenticationRuntimeError, HuaweiAccountJwksFetch, HuaweiAccountJwksFetchError,
    HuaweiAccountJwksRefreshConfig, HuaweiAccountJwksRefreshConfigurationError,
    HuaweiAccountJwksRefreshControl, HuaweiAccountJwksRefreshError, HuaweiAccountJwksRefreshReport,
    HuaweiAccountJwksRefreshShutdown, HuaweiAccountJwksRefreshSupervisor,
    HuaweiAccountJwksRefreshThreadError, HuaweiAccountJwksRefreshThreadHandle,
    HuaweiAccountJwksTransport,
};
pub use huawei_cloud_csms::{
    new_huawei_cloud_csms_secret_provider, HuaweiCloudCsmsConfiguration,
    HuaweiCloudCsmsConfigurationError, HuaweiCloudCsmsHttpConfigurationError,
    HuaweiCloudCsmsHttpTransport, HuaweiCloudCsmsIamTokenError, HuaweiCloudCsmsIamTokenProvider,
    HuaweiCloudCsmsSecretProvider, HuaweiCloudCsmsSecretReference, HuaweiCloudCsmsSecretTransport,
    HuaweiCloudCsmsTransportError,
};

use crate::{
    AppGalleryApplication, AppGalleryJwsTrustAnchor, AppGalleryJwtCredential,
    AppGalleryNotificationAccountResolver, AppGalleryNotificationApplication,
    AppGalleryNotificationEventSink, AppGalleryNotificationHttpService,
    AppGalleryNotificationProcessor, AppGalleryNotificationQueueKey,
    AppGalleryNotificationQueueKeyring, AppGalleryNotificationRefreshGateway,
    AppGalleryNotificationVerifier, AppGalleryNotificationWorker, AppGallerySignedOrderGateway,
    AppGallerySiteTransport, Offer, SqliteAppGalleryNotificationQueue, StoreEnvironment,
    StoreProductKind, Storefront, UnixClock, VerifiedCatalogEntry, VerifiedProductCatalog,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::path::{Component, PathBuf};
use zeroize::Zeroizing;

const CONTRACT: &str = "SC-APPGALLERY-PRODUCTION-v1";
const NOTIFICATION_PATH: &str = "/v1/provider/appgallery/notifications";
const SUPPORTER_PRODUCT_ID: &str = "com.superconnect.commercial.supporter6.v1";
const ALL_DEVICE_PRODUCT_ID: &str = "com.superconnect.commercial.all-device66.v1";
const MAX_CONFIGURATION_BYTES: usize = 16 * 1024;
const MAX_IDENTIFIER_BYTES: usize = 256;
const HUAWEI_ROOT_PEM: &[u8] =
    include_bytes!("../../../commercial/trust/huawei-cbg-root-ca-g2-public.txt");
const HUAWEI_ROOT_DER_SHA256: [u8; 32] = [
    0xdf, 0x21, 0xa3, 0xc0, 0x9f, 0x79, 0x54, 0x57, 0x93, 0x05, 0xf8, 0x5c, 0x64, 0xf8, 0x0c, 0xad,
    0x86, 0xf7, 0x98, 0x53, 0xee, 0x3a, 0x88, 0x7c, 0x1d, 0xec, 0x95, 0xd2, 0x18, 0xdf, 0x3a, 0x37,
];

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AppGalleryProductionError {
    Configuration,
    SecretUnavailable,
    SecretMaterial,
    TrustAnchor,
    Provider,
    Queue,
    Http,
    Catalog,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AppGalleryProductionSecretError {
    Unavailable,
    Rejected,
}

/// Production implementations fetch values from a managed KMS or secret manager. Raw secrets are
/// never accepted in JSON, process environment variables or command-line arguments.
pub trait AppGalleryProductionSecretProvider: Send + Sync {
    fn load_app_gallery_pkcs8(
        &self,
        key_id: &str,
    ) -> Result<Zeroizing<Vec<u8>>, AppGalleryProductionSecretError>;

    fn load_notification_queue_key(
        &self,
        key_id: &str,
    ) -> Result<Zeroizing<Vec<u8>>, AppGalleryProductionSecretError>;
}

#[derive(Clone, Debug)]
pub struct AppGalleryProductionConfiguration {
    application: AppGalleryApplication,
    package_name: String,
    issuer_id: String,
    application_id: String,
    key_id: String,
    supporter_price_observation_sha256: [u8; 32],
    all_device_price_observation_sha256: [u8; 32],
    callback_url: String,
    queue_database_path: PathBuf,
    active_queue_key_id: String,
    historical_queue_key_ids: Vec<String>,
    maximum_queue_attempts: u32,
    maximum_blocking_operations: usize,
    configuration_sha256: [u8; 32],
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ConfigurationWire {
    contract: String,
    application: String,
    environment: String,
    country_code: String,
    currency: String,
    package_name: String,
    issuer_id: String,
    application_id: String,
    key_id: String,
    supporter_product_id: String,
    supporter_price_minor: u32,
    supporter_price_observation_sha256: String,
    all_device_product_id: String,
    all_device_price_minor: u32,
    all_device_price_observation_sha256: String,
    callback_url: String,
    queue_database_path: String,
    active_queue_key_id: String,
    historical_queue_key_ids: Vec<String>,
    maximum_queue_attempts: u32,
    maximum_blocking_operations: usize,
}

impl AppGalleryProductionConfiguration {
    pub fn from_json(bytes: &[u8]) -> Result<Self, AppGalleryProductionError> {
        if bytes.is_empty() || bytes.len() > MAX_CONFIGURATION_BYTES {
            return Err(AppGalleryProductionError::Configuration);
        }
        let wire: ConfigurationWire =
            serde_json::from_slice(bytes).map_err(|_| AppGalleryProductionError::Configuration)?;
        let canonical =
            serde_json::to_vec(&wire).map_err(|_| AppGalleryProductionError::Configuration)?;
        let application = match wire.application.as_str() {
            "harmonyos" if wire.package_name == "com.superconnect.pad" => {
                AppGalleryApplication::HarmonyOs
            }
            "android" if wire.package_name == "com.superconnect.receiver" => {
                AppGalleryApplication::Android
            }
            _ => return Err(AppGalleryProductionError::Configuration),
        };
        if wire.contract != CONTRACT
            || wire.environment != "production"
            || wire.country_code != "CN"
            || wire.currency != "CNY"
            || wire.supporter_product_id != SUPPORTER_PRODUCT_ID
            || wire.all_device_product_id != ALL_DEVICE_PRODUCT_ID
            || wire.supporter_price_minor != Offer::Supporter6.expected_price_minor()
            || wire.all_device_price_minor != Offer::AllDevice66.expected_price_minor()
            || !valid_identifier(&wire.package_name)
            || !valid_identifier(&wire.issuer_id)
            || !valid_identifier(&wire.application_id)
            || !valid_identifier(&wire.key_id)
            || !valid_callback_url(&wire.callback_url)
            || !(1..=100).contains(&wire.maximum_queue_attempts)
            || !(1..=64).contains(&wire.maximum_blocking_operations)
            || !valid_identifier(&wire.active_queue_key_id)
            || wire.historical_queue_key_ids.len() > 7
            || wire.historical_queue_key_ids.iter().any(|value| {
                !valid_identifier(value)
                    || value == &wire.active_queue_key_id
                    || wire
                        .historical_queue_key_ids
                        .iter()
                        .filter(|candidate| *candidate == value)
                        .count()
                        != 1
            })
        {
            return Err(AppGalleryProductionError::Configuration);
        }
        let queue_database_path = PathBuf::from(&wire.queue_database_path);
        if !queue_database_path.is_absolute()
            || !matches!(
                queue_database_path.components().next_back(),
                Some(Component::Normal(_))
            )
        {
            return Err(AppGalleryProductionError::Configuration);
        }
        Ok(Self {
            application,
            package_name: wire.package_name,
            issuer_id: wire.issuer_id,
            application_id: wire.application_id,
            key_id: wire.key_id,
            supporter_price_observation_sha256: parse_sha256(
                &wire.supporter_price_observation_sha256,
            )?,
            all_device_price_observation_sha256: parse_sha256(
                &wire.all_device_price_observation_sha256,
            )?,
            callback_url: wire.callback_url,
            queue_database_path,
            active_queue_key_id: wire.active_queue_key_id,
            historical_queue_key_ids: wire.historical_queue_key_ids,
            maximum_queue_attempts: wire.maximum_queue_attempts,
            maximum_blocking_operations: wire.maximum_blocking_operations,
            configuration_sha256: Sha256::digest(canonical).into(),
        })
    }

    pub fn configuration_sha256(&self) -> &[u8; 32] {
        &self.configuration_sha256
    }
}

pub struct AppGalleryProductionComponents<C> {
    pub order_gateway: AppGallerySignedOrderGateway<AppGallerySiteTransport<C>>,
    pub notification_http: AppGalleryNotificationHttpService<C>,
    pub catalog: VerifiedProductCatalog,
    callback_url: String,
    configuration_sha256: [u8; 32],
}

impl<C> AppGalleryProductionComponents<C> {
    pub fn order_gateway(&self) -> &AppGallerySignedOrderGateway<AppGallerySiteTransport<C>> {
        &self.order_gateway
    }

    pub fn notification_http(&self) -> &AppGalleryNotificationHttpService<C> {
        &self.notification_http
    }

    pub fn catalog(&self) -> &VerifiedProductCatalog {
        &self.catalog
    }

    pub fn callback_url(&self) -> &str {
        &self.callback_url
    }

    pub fn configuration_sha256(&self) -> &[u8; 32] {
        &self.configuration_sha256
    }
}

pub fn build_app_gallery_production<C: UnixClock + Clone>(
    configuration: AppGalleryProductionConfiguration,
    secrets: &impl AppGalleryProductionSecretProvider,
    clock: C,
) -> Result<AppGalleryProductionComponents<C>, AppGalleryProductionError> {
    let trust_anchor = production_trust_anchor()?;
    let order_gateway =
        build_order_gateway(&configuration, secrets, clock.clone(), trust_anchor.clone())?;
    let queue = build_notification_queue(&configuration, secrets)?;
    let expected = AppGalleryNotificationApplication::new(
        configuration.application,
        StoreEnvironment::Production,
        configuration.application_id.clone(),
        configuration.package_name.clone(),
    )
    .map_err(|_| AppGalleryProductionError::Configuration)?;
    let verifier = AppGalleryNotificationVerifier::new(trust_anchor, expected);
    let notification_http = AppGalleryNotificationHttpService::new(
        verifier,
        queue,
        clock,
        configuration.maximum_blocking_operations,
    )
    .map_err(|_| AppGalleryProductionError::Http)?;
    let catalog = build_catalog(&configuration)?;

    Ok(AppGalleryProductionComponents {
        order_gateway,
        notification_http,
        catalog,
        callback_url: configuration.callback_url,
        configuration_sha256: configuration.configuration_sha256,
    })
}

pub type AppGalleryProductionNotificationProcessor<C, R, S> =
    AppGalleryNotificationProcessor<AppGallerySignedOrderGateway<AppGallerySiteTransport<C>>, R, S>;

pub fn build_app_gallery_notification_processor<C, R, S>(
    configuration: &AppGalleryProductionConfiguration,
    secrets: &impl AppGalleryProductionSecretProvider,
    clock: C,
    resolver: R,
    sink: S,
    lease_seconds: u64,
    base_retry_seconds: u64,
) -> Result<AppGalleryProductionNotificationProcessor<C, R, S>, AppGalleryProductionError>
where
    C: UnixClock + Clone,
    R: AppGalleryNotificationAccountResolver,
    S: AppGalleryNotificationEventSink,
{
    let trust_anchor = production_trust_anchor()?;
    let order_gateway = build_order_gateway(configuration, secrets, clock, trust_anchor)?;
    let queue = build_notification_queue(configuration, secrets)?;
    let catalog = build_catalog(configuration)?;
    let gateway = AppGalleryNotificationRefreshGateway::new(order_gateway, resolver, catalog);
    let worker = AppGalleryNotificationWorker::new(lease_seconds, base_retry_seconds)
        .map_err(|_| AppGalleryProductionError::Queue)?;
    Ok(AppGalleryNotificationProcessor::new(
        worker, queue, gateway, sink,
    ))
}

fn production_trust_anchor() -> Result<AppGalleryJwsTrustAnchor, AppGalleryProductionError> {
    let trust_anchor = AppGalleryJwsTrustAnchor::from_root_pem(HUAWEI_ROOT_PEM)
        .map_err(|_| AppGalleryProductionError::TrustAnchor)?;
    if trust_anchor.root_der_sha256() != HUAWEI_ROOT_DER_SHA256 {
        return Err(AppGalleryProductionError::TrustAnchor);
    }
    Ok(trust_anchor)
}

fn build_order_gateway<C: UnixClock + Clone>(
    configuration: &AppGalleryProductionConfiguration,
    secrets: &impl AppGalleryProductionSecretProvider,
    clock: C,
    trust_anchor: AppGalleryJwsTrustAnchor,
) -> Result<AppGallerySignedOrderGateway<AppGallerySiteTransport<C>>, AppGalleryProductionError> {
    let mut private_key = secrets
        .load_app_gallery_pkcs8(&configuration.key_id)
        .map_err(|_| AppGalleryProductionError::SecretUnavailable)?;
    if private_key.is_empty() || private_key.len() > 16 * 1024 {
        return Err(AppGalleryProductionError::SecretMaterial);
    }
    let credential = AppGalleryJwtCredential::from_pkcs8_der(
        configuration.application,
        configuration.issuer_id.clone(),
        configuration.application_id.clone(),
        configuration.key_id.clone(),
        std::mem::take(&mut *private_key),
    )
    .map_err(|_| AppGalleryProductionError::SecretMaterial)?;
    let transport = AppGallerySiteTransport::china_with_clock(credential, clock)
        .map_err(|_| AppGalleryProductionError::Provider)?;
    AppGallerySignedOrderGateway::new(transport, trust_anchor)
        .map_err(|_| AppGalleryProductionError::Provider)
}

fn build_notification_queue(
    configuration: &AppGalleryProductionConfiguration,
    secrets: &impl AppGalleryProductionSecretProvider,
) -> Result<SqliteAppGalleryNotificationQueue, AppGalleryProductionError> {
    let active = load_queue_key(secrets, configuration.active_queue_key_id.clone())?;
    let historical = configuration
        .historical_queue_key_ids
        .iter()
        .cloned()
        .map(|key_id| load_queue_key(secrets, key_id))
        .collect::<Result<Vec<_>, _>>()?;
    let keyring = AppGalleryNotificationQueueKeyring::new(active, historical)
        .map_err(|_| AppGalleryProductionError::SecretMaterial)?;
    SqliteAppGalleryNotificationQueue::open(
        configuration.queue_database_path.clone(),
        keyring,
        configuration.maximum_queue_attempts,
    )
    .map_err(|_| AppGalleryProductionError::Queue)
}

fn build_catalog(
    configuration: &AppGalleryProductionConfiguration,
) -> Result<VerifiedProductCatalog, AppGalleryProductionError> {
    VerifiedProductCatalog::new([
        VerifiedCatalogEntry {
            storefront: Storefront::AppGallery,
            product_id: SUPPORTER_PRODUCT_ID.to_owned(),
            offer: Offer::Supporter6,
            kind: StoreProductKind::NonConsumable,
            currency: "CNY".to_owned(),
            price_minor: Offer::Supporter6.expected_price_minor(),
            price_observation_sha256: configuration.supporter_price_observation_sha256,
        },
        VerifiedCatalogEntry {
            storefront: Storefront::AppGallery,
            product_id: ALL_DEVICE_PRODUCT_ID.to_owned(),
            offer: Offer::AllDevice66,
            kind: StoreProductKind::NonConsumable,
            currency: "CNY".to_owned(),
            price_minor: Offer::AllDevice66.expected_price_minor(),
            price_observation_sha256: configuration.all_device_price_observation_sha256,
        },
    ])
    .map_err(|_| AppGalleryProductionError::Catalog)
}

fn load_queue_key(
    secrets: &impl AppGalleryProductionSecretProvider,
    key_id: String,
) -> Result<AppGalleryNotificationQueueKey, AppGalleryProductionError> {
    let bytes = secrets
        .load_notification_queue_key(&key_id)
        .map_err(|_| AppGalleryProductionError::SecretUnavailable)?;
    if bytes.len() != 32 || bytes.iter().all(|value| *value == 0) {
        return Err(AppGalleryProductionError::SecretMaterial);
    }
    let mut owned = [0_u8; 32];
    owned.copy_from_slice(bytes.as_slice());
    AppGalleryNotificationQueueKey::new(key_id, owned)
        .map_err(|_| AppGalleryProductionError::SecretMaterial)
}

fn parse_sha256(value: &str) -> Result<[u8; 32], AppGalleryProductionError> {
    if value.len() != 64
        || !value
            .bytes()
            .all(|byte| byte.is_ascii_digit() || matches!(byte, b'a'..=b'f'))
    {
        return Err(AppGalleryProductionError::Configuration);
    }
    let mut result = [0_u8; 32];
    for (index, output) in result.iter_mut().enumerate() {
        *output = u8::from_str_radix(&value[index * 2..index * 2 + 2], 16)
            .map_err(|_| AppGalleryProductionError::Configuration)?;
    }
    if result.iter().all(|value| *value == 0) {
        return Err(AppGalleryProductionError::Configuration);
    }
    Ok(result)
}

fn valid_identifier(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= MAX_IDENTIFIER_BYTES
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'-' | b'_' | b':'))
}

fn valid_callback_url(value: &str) -> bool {
    if value.len() > 2048 || !value.is_ascii() {
        return false;
    }
    let Some(rest) = value.strip_prefix("https://") else {
        return false;
    };
    let Some((authority, path)) = rest.split_once('/') else {
        return false;
    };
    if format!("/{path}") != NOTIFICATION_PATH
        || authority.len() > 253
        || !authority.contains('.')
        || authority.contains('@')
        || authority.contains(':')
    {
        return false;
    }
    let labels = authority.split('.').collect::<Vec<_>>();
    labels.len() >= 2
        && labels.iter().all(|label| {
            !label.is_empty()
                && label.len() <= 63
                && !label.starts_with('-')
                && !label.ends_with('-')
                && label
                    .bytes()
                    .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'-')
        })
        && labels
            .last()
            .is_some_and(|label| label.bytes().any(|byte| byte.is_ascii_lowercase()))
}
