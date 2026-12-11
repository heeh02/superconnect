//! Strict CSMS secret-version and atomic TLS-bundle decoding.

use super::HuaweiCloudCsmsSecretReference;
use base64::engine::general_purpose::STANDARD;
use base64::Engine as _;
use serde::Deserialize;
use std::collections::BTreeSet;
use zeroize::{Zeroize, Zeroizing};

pub(super) const MAX_RESPONSE_BYTES: usize = 256 * 1024;
const MAX_SECRET_BINARY_BYTES: usize = 64 * 1024;
const MAX_SECRET_STRING_BYTES: usize = 256 * 1024;
const MAX_TLS_CERTIFICATE_CHAIN_BYTES: usize = 128 * 1024;
const MAX_TLS_PRIVATE_KEY_BYTES: usize = 32 * 1024;

#[derive(Clone)]
pub(super) struct TlsBundle {
    pub(super) certificate_chain: Vec<Vec<u8>>,
    pub(super) private_key: Zeroizing<Vec<u8>>,
}

pub(super) enum SecretValue {
    Binary(Zeroizing<Vec<u8>>),
    String(Zeroizing<String>),
}

#[derive(Clone, Copy)]
pub(super) enum ProviderError {
    Unavailable,
    Rejected,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SecretResponse {
    version: SecretVersion,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SecretVersion {
    version_metadata: SecretVersionMetadata,
    #[serde(default)]
    secret_binary: Option<String>,
    #[serde(default)]
    secret_string: Option<String>,
}

impl Drop for SecretVersion {
    fn drop(&mut self) {
        if let Some(value) = self.secret_binary.as_mut() {
            value.zeroize();
        }
        if let Some(value) = self.secret_string.as_mut() {
            value.zeroize();
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SecretVersionMetadata {
    id: String,
    create_time: u64,
    #[serde(default)]
    expire_time: Option<u64>,
    kms_key_id: String,
    secret_name: String,
    version_stages: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct TlsBundleWire {
    contract: String,
    #[serde(rename = "certificateChainDERBase64")]
    certificate_chain_der_base64: Vec<String>,
    #[serde(rename = "privateKeyPKCS8DERBase64")]
    private_key_pkcs8_der_base64: String,
}

impl Drop for TlsBundleWire {
    fn drop(&mut self) {
        self.private_key_pkcs8_der_base64.zeroize();
    }
}

pub(super) fn parse_secret_response(
    response: &[u8],
    reference: &HuaweiCloudCsmsSecretReference,
) -> Result<SecretValue, ProviderError> {
    if response.is_empty() || response.len() > MAX_RESPONSE_BYTES {
        return Err(ProviderError::Rejected);
    }
    let mut response: SecretResponse =
        serde_json::from_slice(response).map_err(|_| ProviderError::Rejected)?;
    let metadata = &response.version.version_metadata;
    let stages: BTreeSet<&str> = metadata.version_stages.iter().map(String::as_str).collect();
    if metadata.id != reference.version_id
        || metadata.secret_name != reference.secret_name
        || metadata.create_time == 0
        || metadata.expire_time.is_some()
        || !valid_metadata_id(&metadata.kms_key_id)
        || metadata.version_stages.len() > 16
        || stages.len() != metadata.version_stages.len()
        || metadata
            .version_stages
            .iter()
            .any(|value| !valid_metadata_id(value))
    {
        return Err(ProviderError::Rejected);
    }
    match (
        response.version.secret_binary.take(),
        response.version.secret_string.take(),
    ) {
        (Some(mut encoded), None) => {
            let decoded = decode_standard_base64(&encoded, MAX_SECRET_BINARY_BYTES)?;
            encoded.zeroize();
            Ok(SecretValue::Binary(Zeroizing::new(decoded)))
        }
        (None, Some(value)) if !value.is_empty() && value.len() <= MAX_SECRET_STRING_BYTES => {
            Ok(SecretValue::String(Zeroizing::new(value)))
        }
        _ => Err(ProviderError::Rejected),
    }
}

pub(super) fn parse_tls_bundle(bytes: &[u8]) -> Result<TlsBundle, ProviderError> {
    let mut wire: TlsBundleWire =
        serde_json::from_slice(bytes).map_err(|_| ProviderError::Rejected)?;
    if wire.contract != "SC-CSMS-TLS-BUNDLE-v1"
        || wire.certificate_chain_der_base64.is_empty()
        || wire.certificate_chain_der_base64.len() > 8
    {
        return Err(ProviderError::Rejected);
    }
    let mut total = 0_usize;
    let mut certificates = Vec::with_capacity(wire.certificate_chain_der_base64.len());
    for encoded in &wire.certificate_chain_der_base64 {
        let certificate = decode_standard_base64(encoded, MAX_TLS_CERTIFICATE_CHAIN_BYTES)?;
        total = total
            .checked_add(certificate.len())
            .ok_or(ProviderError::Rejected)?;
        if certificate.is_empty() || total > MAX_TLS_CERTIFICATE_CHAIN_BYTES {
            return Err(ProviderError::Rejected);
        }
        certificates.push(certificate);
    }
    let private_key = decode_standard_base64(
        &wire.private_key_pkcs8_der_base64,
        MAX_TLS_PRIVATE_KEY_BYTES,
    )?;
    wire.private_key_pkcs8_der_base64.zeroize();
    if private_key.is_empty() {
        return Err(ProviderError::Rejected);
    }
    Ok(TlsBundle {
        certificate_chain: certificates,
        private_key: Zeroizing::new(private_key),
    })
}

fn decode_standard_base64(value: &str, maximum: usize) -> Result<Vec<u8>, ProviderError> {
    if value.is_empty() || value.len() > maximum.saturating_mul(2) {
        return Err(ProviderError::Rejected);
    }
    let decoded = STANDARD
        .decode(value)
        .map_err(|_| ProviderError::Rejected)?;
    if decoded.is_empty() || decoded.len() > maximum || STANDARD.encode(&decoded) != value {
        return Err(ProviderError::Rejected);
    }
    Ok(decoded)
}

fn valid_metadata_id(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 64
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-'))
}
