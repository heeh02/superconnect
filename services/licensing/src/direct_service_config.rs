//! Strict non-secret configuration for the direct license-service process.

use crate::{
    DirectServiceConfiguration, LicenseHttpsConfiguration, LicenseHttpsConfigurationError,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::net::{IpAddr, SocketAddr};
use std::path::{Component, Path, PathBuf};

const CONTRACT: &str = "SC-DIRECT-SERVICE-PRODUCTION-v1";
const MAX_CONFIGURATION_BYTES: usize = 16 * 1024;
const MAX_IDENTIFIER_BYTES: usize = 256;
const MAX_AUDIENCE_BYTES: usize = 128;
const MAX_PADDLE_CLIENT_TOKEN_BYTES: usize = 512;

#[derive(Clone, Debug)]
pub struct DirectServiceProductionConfiguration {
    direct: DirectServiceConfiguration,
    issuer: String,
    key_id: String,
    https: LicenseHttpsConfiguration,
    secret_directory: PathBuf,
    configuration_sha256: [u8; 32],
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum DirectServiceProductionConfigurationError {
    Input,
    Https(LicenseHttpsConfigurationError),
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ConfigurationWire {
    contract: String,
    issuer: String,
    key_id: String,
    bind_address: String,
    header_timeout_seconds: u64,
    body_idle_timeout_seconds: u64,
    body_deadline_seconds: u64,
    graceful_shutdown_seconds: u64,
    database_path: String,
    allowed_audiences: Vec<String>,
    challenge_lifetime_seconds: u64,
    rate_limit_maximum_requests: u32,
    rate_limit_window_seconds: u64,
    license_maximum_blocking_operations: usize,
    email_maximum_blocking_operations: usize,
    supporter_price_id: String,
    all_device_price_id: String,
    supporter_price_observation_sha256: String,
    all_device_price_observation_sha256: String,
    paddle_client_token: String,
    sender_address: String,
    sender_name: String,
    secret_directory: String,
}

impl DirectServiceProductionConfiguration {
    pub fn from_json(bytes: &[u8]) -> Result<Self, DirectServiceProductionConfigurationError> {
        if bytes.is_empty() || bytes.len() > MAX_CONFIGURATION_BYTES {
            return Err(DirectServiceProductionConfigurationError::Input);
        }
        let wire: ConfigurationWire = serde_json::from_slice(bytes)
            .map_err(|_| DirectServiceProductionConfigurationError::Input)?;
        let canonical = serde_json::to_vec(&wire)
            .map_err(|_| DirectServiceProductionConfigurationError::Input)?;
        if wire.contract != CONTRACT
            || !valid_production_issuer(&wire.issuer)
            || !valid_identifier(&wire.key_id, MAX_IDENTIFIER_BYTES)
            || wire.allowed_audiences.is_empty()
            || wire
                .allowed_audiences
                .iter()
                .any(|value| !valid_identifier(value, MAX_AUDIENCE_BYTES))
            || !valid_absolute_path(&wire.database_path)
            || !valid_absolute_path(&wire.secret_directory)
            || !valid_live_paddle_client_token(&wire.paddle_client_token)
            || !valid_production_sender(&wire.sender_address)
        {
            return Err(DirectServiceProductionConfigurationError::Input);
        }
        let bind_address: SocketAddr = wire
            .bind_address
            .parse()
            .map_err(|_| DirectServiceProductionConfigurationError::Input)?;
        if bind_address.port() == 0 {
            return Err(DirectServiceProductionConfigurationError::Input);
        }
        let https = LicenseHttpsConfiguration::new(
            bind_address,
            wire.header_timeout_seconds,
            wire.body_idle_timeout_seconds,
            wire.body_deadline_seconds,
            wire.graceful_shutdown_seconds,
        )
        .map_err(DirectServiceProductionConfigurationError::Https)?;
        let supporter_price_observation_sha256 =
            parse_sha256(&wire.supporter_price_observation_sha256)?;
        let all_device_price_observation_sha256 =
            parse_sha256(&wire.all_device_price_observation_sha256)?;
        let configuration_sha256 = Sha256::digest(canonical).into();
        let direct = DirectServiceConfiguration {
            database_path: PathBuf::from(&wire.database_path),
            allowed_audiences: wire.allowed_audiences,
            challenge_lifetime_seconds: wire.challenge_lifetime_seconds,
            rate_limit_maximum_requests: wire.rate_limit_maximum_requests,
            rate_limit_window_seconds: wire.rate_limit_window_seconds,
            license_maximum_blocking_operations: wire.license_maximum_blocking_operations,
            email_maximum_blocking_operations: wire.email_maximum_blocking_operations,
            supporter_price_id: wire.supporter_price_id,
            all_device_price_id: wire.all_device_price_id,
            supporter_price_observation_sha256,
            all_device_price_observation_sha256,
            paddle_client_token: wire.paddle_client_token,
            sender_address: wire.sender_address,
            sender_name: wire.sender_name,
        };
        Ok(Self {
            direct,
            issuer: wire.issuer,
            key_id: wire.key_id,
            https,
            secret_directory: PathBuf::from(wire.secret_directory),
            configuration_sha256,
        })
    }

    pub fn secret_directory(&self) -> &Path {
        &self.secret_directory
    }

    pub fn configuration_sha256(&self) -> &[u8; 32] {
        &self.configuration_sha256
    }

    pub(crate) fn direct_service_configuration(&self) -> DirectServiceConfiguration {
        self.direct.clone()
    }

    pub(crate) fn issuer(&self) -> &str {
        &self.issuer
    }

    pub(crate) fn key_id(&self) -> &str {
        &self.key_id
    }

    pub(crate) fn https_configuration(&self) -> LicenseHttpsConfiguration {
        self.https
    }
}

fn parse_sha256(value: &str) -> Result<[u8; 32], DirectServiceProductionConfigurationError> {
    if value.len() != 64
        || !value
            .bytes()
            .all(|byte| byte.is_ascii_digit() || matches!(byte, b'a'..=b'f'))
    {
        return Err(DirectServiceProductionConfigurationError::Input);
    }
    let mut result = [0_u8; 32];
    for (index, output) in result.iter_mut().enumerate() {
        *output = u8::from_str_radix(&value[index * 2..index * 2 + 2], 16)
            .map_err(|_| DirectServiceProductionConfigurationError::Input)?;
    }
    if result.iter().all(|value| *value == 0) {
        return Err(DirectServiceProductionConfigurationError::Input);
    }
    Ok(result)
}

fn valid_identifier(value: &str, maximum: usize) -> bool {
    !value.is_empty()
        && value.len() <= maximum
        && value.chars().all(|character| !character.is_control())
}

fn valid_live_paddle_client_token(value: &str) -> bool {
    value.starts_with("live_")
        && value.len() > "live_".len()
        && value.len() <= MAX_PADDLE_CLIENT_TOKEN_BYTES
        && value.is_ascii()
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-'))
}

fn valid_production_issuer(value: &str) -> bool {
    let Some(authority) = value.strip_prefix("https://") else {
        return false;
    };
    if authority.is_empty()
        || !value.is_ascii()
        || authority.chars().any(|character| {
            character.is_whitespace() || matches!(character, '/' | '?' | '#' | '@')
        })
        || authority.matches(':').count() > 1
    {
        return false;
    }
    let (host, port) = authority
        .split_once(':')
        .map_or((authority, None), |(host, port)| (host, Some(port)));
    if port.is_some_and(|value| value.parse::<u16>().ok().is_none_or(|port| port == 0)) {
        return false;
    }
    let host = host.to_ascii_lowercase();
    if let Ok(address) = host.parse::<IpAddr>() {
        return !address.is_loopback() && !address.is_unspecified() && !address.is_multicast();
    }
    let labels = host.split('.').collect::<Vec<_>>();
    !host.is_empty()
        && labels.len() >= 2
        && labels.iter().all(|label| {
            !label.is_empty()
                && label.len() <= 63
                && !label.starts_with('-')
                && !label.ends_with('-')
                && label
                    .bytes()
                    .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')
                && !matches!(*label, "example" | "test" | "invalid" | "localhost")
        })
}

fn valid_production_sender(value: &str) -> bool {
    let Ok(normalized) = crate::email_activation::normalize_email(value) else {
        return false;
    };
    let Some((_, domain)) = normalized.rsplit_once('@') else {
        return false;
    };
    !domain
        .split('.')
        .any(|label| matches!(label, "example" | "test" | "invalid" | "localhost"))
}

fn valid_absolute_path(value: &str) -> bool {
    let path = Path::new(value);
    path.is_absolute()
        && path
            .components()
            .next_back()
            .is_some_and(|component| matches!(component, Component::Normal(_)))
        && path
            .components()
            .all(|component| !matches!(component, Component::ParentDir))
}
