//! Huawei Cloud CSMS exact-version secret authority for production composition.

mod http;
mod parse;
pub use http::{
    new_huawei_cloud_csms_secret_provider, HuaweiCloudCsmsHttpConfigurationError,
    HuaweiCloudCsmsHttpTransport, HuaweiCloudCsmsIamTokenError, HuaweiCloudCsmsIamTokenProvider,
};
use parse::{parse_secret_response, parse_tls_bundle, ProviderError, SecretValue, TlsBundle};

use crate::{
    AppGalleryProductionSecretError, AppGalleryProductionSecretProvider, LicenseAuditSecretError,
    LicenseAuditSecretProvider, LicenseBackupSecretError, LicenseBackupSecretProvider,
    LicenseHttpsSecretError, LicenseHttpsTlsSecretProvider,
};
use std::collections::{BTreeMap, BTreeSet};
use std::sync::Mutex;
use zeroize::Zeroizing;

const MAX_APP_GALLERY_KEY_BYTES: usize = 16 * 1024;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum HuaweiCloudCsmsConfigurationError {
    Endpoint,
    ProjectId,
    Reference,
    Mapping,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct HuaweiCloudCsmsSecretReference {
    secret_name: String,
    version_id: String,
}

impl HuaweiCloudCsmsSecretReference {
    pub fn new(
        secret_name: String,
        version_id: String,
    ) -> Result<Self, HuaweiCloudCsmsConfigurationError> {
        if !valid_secret_name(&secret_name) || !valid_version_id(&version_id) {
            return Err(HuaweiCloudCsmsConfigurationError::Reference);
        }
        Ok(Self {
            secret_name,
            version_id,
        })
    }

    pub fn secret_name(&self) -> &str {
        &self.secret_name
    }

    pub fn version_id(&self) -> &str {
        &self.version_id
    }
}

#[derive(Clone, Debug)]
pub struct HuaweiCloudCsmsConfiguration {
    endpoint: String,
    project_id: String,
    app_gallery_keys: BTreeMap<String, HuaweiCloudCsmsSecretReference>,
    queue_keys: BTreeMap<String, HuaweiCloudCsmsSecretReference>,
    backup_keys: BTreeMap<String, HuaweiCloudCsmsSecretReference>,
    audit_keys: BTreeMap<String, HuaweiCloudCsmsSecretReference>,
    tls_bundle: HuaweiCloudCsmsSecretReference,
}

impl HuaweiCloudCsmsConfiguration {
    pub fn new(
        endpoint: String,
        project_id: String,
        app_gallery_keys: BTreeMap<String, HuaweiCloudCsmsSecretReference>,
        queue_keys: BTreeMap<String, HuaweiCloudCsmsSecretReference>,
        backup_keys: BTreeMap<String, HuaweiCloudCsmsSecretReference>,
        audit_keys: BTreeMap<String, HuaweiCloudCsmsSecretReference>,
        tls_bundle: HuaweiCloudCsmsSecretReference,
    ) -> Result<Self, HuaweiCloudCsmsConfigurationError> {
        validate_endpoint(&endpoint)?;
        if project_id.len() != 32
            || !project_id
                .bytes()
                .all(|value| value.is_ascii_hexdigit() && !value.is_ascii_uppercase())
        {
            return Err(HuaweiCloudCsmsConfigurationError::ProjectId);
        }
        if app_gallery_keys.is_empty()
            || queue_keys.is_empty()
            || backup_keys.is_empty()
            || audit_keys.is_empty()
            || app_gallery_keys
                .keys()
                .any(|value| !valid_logical_id(value))
            || queue_keys.keys().any(|value| !valid_logical_id(value))
            || backup_keys.keys().any(|value| !valid_logical_id(value))
            || audit_keys.keys().any(|value| !valid_logical_id(value))
        {
            return Err(HuaweiCloudCsmsConfigurationError::Mapping);
        }
        let mut references = BTreeSet::new();
        for reference in app_gallery_keys
            .values()
            .chain(queue_keys.values())
            .chain(backup_keys.values())
            .chain(audit_keys.values())
            .chain(std::iter::once(&tls_bundle))
        {
            if !references.insert((reference.secret_name.clone(), reference.version_id.clone())) {
                return Err(HuaweiCloudCsmsConfigurationError::Mapping);
            }
        }
        Ok(Self {
            endpoint,
            project_id,
            app_gallery_keys,
            queue_keys,
            backup_keys,
            audit_keys,
            tls_bundle,
        })
    }

    pub fn endpoint(&self) -> &str {
        &self.endpoint
    }

    pub fn project_id(&self) -> &str {
        &self.project_id
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum HuaweiCloudCsmsTransportError {
    Unavailable,
    Rejected,
}

pub trait HuaweiCloudCsmsSecretTransport: Send + Sync {
    fn fetch_secret_version(
        &self,
        project_id: &str,
        reference: &HuaweiCloudCsmsSecretReference,
    ) -> Result<Zeroizing<Vec<u8>>, HuaweiCloudCsmsTransportError>;
}

pub struct HuaweiCloudCsmsSecretProvider<T> {
    configuration: HuaweiCloudCsmsConfiguration,
    transport: T,
    tls_bundle: Mutex<Option<TlsBundle>>,
}

impl<T> HuaweiCloudCsmsSecretProvider<T> {
    pub fn from_transport(configuration: HuaweiCloudCsmsConfiguration, transport: T) -> Self {
        Self {
            configuration,
            transport,
            tls_bundle: Mutex::new(None),
        }
    }

    pub fn transport(&self) -> &T {
        &self.transport
    }
}

impl<T: HuaweiCloudCsmsSecretTransport> HuaweiCloudCsmsSecretProvider<T> {
    fn binary_secret(
        &self,
        reference: &HuaweiCloudCsmsSecretReference,
    ) -> Result<Zeroizing<Vec<u8>>, ProviderError> {
        match self.secret(reference)? {
            SecretValue::Binary(value) => Ok(value),
            SecretValue::String(_) => Err(ProviderError::Rejected),
        }
    }

    fn secret(
        &self,
        reference: &HuaweiCloudCsmsSecretReference,
    ) -> Result<SecretValue, ProviderError> {
        let response = self
            .transport
            .fetch_secret_version(&self.configuration.project_id, reference)
            .map_err(map_transport_error)?;
        parse_secret_response(&response, reference)
    }

    fn tls_bundle(&self) -> Result<TlsBundle, ProviderError> {
        let mut cache = self
            .tls_bundle
            .lock()
            .map_err(|_| ProviderError::Unavailable)?;
        if let Some(bundle) = cache.as_ref() {
            return Ok(bundle.clone());
        }
        let SecretValue::String(value) = self.secret(&self.configuration.tls_bundle)? else {
            return Err(ProviderError::Rejected);
        };
        let bundle = parse_tls_bundle(value.as_bytes())?;
        *cache = Some(bundle.clone());
        Ok(bundle)
    }
}

impl<T: HuaweiCloudCsmsSecretTransport> AppGalleryProductionSecretProvider
    for HuaweiCloudCsmsSecretProvider<T>
{
    fn load_app_gallery_pkcs8(
        &self,
        key_id: &str,
    ) -> Result<Zeroizing<Vec<u8>>, AppGalleryProductionSecretError> {
        let reference = self
            .configuration
            .app_gallery_keys
            .get(key_id)
            .ok_or(AppGalleryProductionSecretError::Rejected)?;
        let value = self.binary_secret(reference).map_err(map_app_error)?;
        if value.is_empty() || value.len() > MAX_APP_GALLERY_KEY_BYTES {
            return Err(AppGalleryProductionSecretError::Rejected);
        }
        Ok(value)
    }

    fn load_notification_queue_key(
        &self,
        key_id: &str,
    ) -> Result<Zeroizing<Vec<u8>>, AppGalleryProductionSecretError> {
        let reference = self
            .configuration
            .queue_keys
            .get(key_id)
            .ok_or(AppGalleryProductionSecretError::Rejected)?;
        let value = self.binary_secret(reference).map_err(map_app_error)?;
        if value.len() != 32 {
            return Err(AppGalleryProductionSecretError::Rejected);
        }
        Ok(value)
    }
}

impl<T: HuaweiCloudCsmsSecretTransport> LicenseHttpsTlsSecretProvider
    for HuaweiCloudCsmsSecretProvider<T>
{
    fn load_certificate_chain_der(&self) -> Result<Vec<Vec<u8>>, LicenseHttpsSecretError> {
        self.tls_bundle()
            .map(|bundle| bundle.certificate_chain)
            .map_err(map_tls_error)
    }

    fn load_private_key_pkcs8_der(&self) -> Result<Zeroizing<Vec<u8>>, LicenseHttpsSecretError> {
        self.tls_bundle()
            .map(|mut bundle| Zeroizing::new(std::mem::take(&mut *bundle.private_key)))
            .map_err(map_tls_error)
    }
}

impl<T: HuaweiCloudCsmsSecretTransport> LicenseBackupSecretProvider
    for HuaweiCloudCsmsSecretProvider<T>
{
    fn load_backup_key(
        &self,
        key_id: &str,
    ) -> Result<Zeroizing<Vec<u8>>, LicenseBackupSecretError> {
        let reference = self
            .configuration
            .backup_keys
            .get(key_id)
            .ok_or(LicenseBackupSecretError::Rejected)?;
        let value = self.binary_secret(reference).map_err(|error| match error {
            ProviderError::Unavailable => LicenseBackupSecretError::Unavailable,
            ProviderError::Rejected => LicenseBackupSecretError::Rejected,
        })?;
        if value.len() != 32 {
            return Err(LicenseBackupSecretError::Rejected);
        }
        Ok(value)
    }
}

impl<T: HuaweiCloudCsmsSecretTransport> LicenseAuditSecretProvider
    for HuaweiCloudCsmsSecretProvider<T>
{
    fn load_audit_key(&self, key_id: &str) -> Result<Zeroizing<Vec<u8>>, LicenseAuditSecretError> {
        let reference = self
            .configuration
            .audit_keys
            .get(key_id)
            .ok_or(LicenseAuditSecretError::Rejected)?;
        let value = self.binary_secret(reference).map_err(|error| match error {
            ProviderError::Unavailable => LicenseAuditSecretError::Unavailable,
            ProviderError::Rejected => LicenseAuditSecretError::Rejected,
        })?;
        if value.len() != 32 {
            return Err(LicenseAuditSecretError::Rejected);
        }
        Ok(value)
    }
}

fn validate_endpoint(value: &str) -> Result<(), HuaweiCloudCsmsConfigurationError> {
    let url =
        reqwest::Url::parse(value).map_err(|_| HuaweiCloudCsmsConfigurationError::Endpoint)?;
    let host = url
        .host_str()
        .ok_or(HuaweiCloudCsmsConfigurationError::Endpoint)?;
    let labels: Vec<&str> = host.split('.').collect();
    if url.scheme() != "https"
        || url.port().is_some()
        || !url.username().is_empty()
        || url.password().is_some()
        || url.query().is_some()
        || url.fragment().is_some()
        || url.path() != "/"
        || labels.len() != 4
        || labels[0] != "kms"
        || labels[2] != "myhuaweicloud"
        || labels[3] != "com"
        || !valid_region(labels[1])
    {
        return Err(HuaweiCloudCsmsConfigurationError::Endpoint);
    }
    Ok(())
}

fn valid_secret_name(value: &str) -> bool {
    (1..=64).contains(&value.len())
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-'))
}

fn valid_version_id(value: &str) -> bool {
    value.strip_prefix('v').is_some_and(|digits| {
        (1..=10).contains(&digits.len())
            && !digits.starts_with('0')
            && digits.bytes().all(|b| b.is_ascii_digit())
    })
}

fn valid_logical_id(value: &str) -> bool {
    !value.is_empty() && value.len() <= 128 && value.bytes().all(|byte| byte.is_ascii_graphic())
}

fn valid_region(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 32
        && !value.starts_with('-')
        && !value.ends_with('-')
        && value
            .bytes()
            .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'-')
}

fn map_transport_error(error: HuaweiCloudCsmsTransportError) -> ProviderError {
    match error {
        HuaweiCloudCsmsTransportError::Unavailable => ProviderError::Unavailable,
        HuaweiCloudCsmsTransportError::Rejected => ProviderError::Rejected,
    }
}

fn map_app_error(error: ProviderError) -> AppGalleryProductionSecretError {
    match error {
        ProviderError::Unavailable => AppGalleryProductionSecretError::Unavailable,
        ProviderError::Rejected => AppGalleryProductionSecretError::Rejected,
    }
}

fn map_tls_error(error: ProviderError) -> LicenseHttpsSecretError {
    match error {
        ProviderError::Unavailable => LicenseHttpsSecretError::Unavailable,
        ProviderError::Rejected => LicenseHttpsSecretError::Rejected,
    }
}
