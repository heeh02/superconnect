//! Fixed Huawei Cloud CSMS HTTPS transport with externally owned IAM token refresh.

use super::parse::MAX_RESPONSE_BYTES;
use super::{
    HuaweiCloudCsmsConfiguration, HuaweiCloudCsmsSecretProvider, HuaweiCloudCsmsSecretReference,
    HuaweiCloudCsmsSecretTransport, HuaweiCloudCsmsTransportError,
};
use reqwest::blocking::{Client, Response};
use reqwest::header::{
    HeaderName, HeaderValue, ACCEPT, CACHE_CONTROL, CONTENT_LENGTH, CONTENT_TYPE, USER_AGENT,
};
use reqwest::redirect::Policy;
use reqwest::StatusCode;
use std::io::Read;
use std::time::Duration;
use zeroize::Zeroizing;

const MAX_IAM_TOKEN_BYTES: usize = 8 * 1024;
const MAX_ATTEMPTS: usize = 3;
const X_AUTH_TOKEN: HeaderName = HeaderName::from_static("x-auth-token");

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum HuaweiCloudCsmsIamTokenError {
    Unavailable,
    Rejected,
}

pub trait HuaweiCloudCsmsIamTokenProvider: Send + Sync {
    fn x_auth_token(&self) -> Result<Zeroizing<String>, HuaweiCloudCsmsIamTokenError>;
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum HuaweiCloudCsmsHttpConfigurationError {
    Client,
}

pub struct HuaweiCloudCsmsHttpTransport<A> {
    endpoint: String,
    client: Client,
    authentication: A,
}

impl<A> HuaweiCloudCsmsHttpTransport<A> {
    fn new(
        endpoint: String,
        authentication: A,
    ) -> Result<Self, HuaweiCloudCsmsHttpConfigurationError> {
        let client = Client::builder()
            .https_only(true)
            .min_tls_version(reqwest::tls::Version::TLS_1_2)
            .redirect(Policy::none())
            .no_proxy()
            .connect_timeout(Duration::from_secs(10))
            .timeout(Duration::from_secs(20))
            .pool_max_idle_per_host(1)
            .build()
            .map_err(|_| HuaweiCloudCsmsHttpConfigurationError::Client)?;
        Ok(Self {
            endpoint,
            client,
            authentication,
        })
    }
}

impl<A: HuaweiCloudCsmsIamTokenProvider> HuaweiCloudCsmsSecretTransport
    for HuaweiCloudCsmsHttpTransport<A>
{
    fn fetch_secret_version(
        &self,
        project_id: &str,
        reference: &HuaweiCloudCsmsSecretReference,
    ) -> Result<Zeroizing<Vec<u8>>, HuaweiCloudCsmsTransportError> {
        for attempt in 0..MAX_ATTEMPTS {
            match self.fetch_once(project_id, reference) {
                Ok(response) => return Ok(response),
                Err(error)
                    if error.error == HuaweiCloudCsmsTransportError::Unavailable
                        && attempt + 1 < MAX_ATTEMPTS =>
                {
                    std::thread::sleep(error.retry_after);
                }
                Err(error) => return Err(error.error),
            }
        }
        Err(HuaweiCloudCsmsTransportError::Unavailable)
    }
}

impl<A: HuaweiCloudCsmsIamTokenProvider> HuaweiCloudCsmsHttpTransport<A> {
    fn fetch_once(
        &self,
        project_id: &str,
        reference: &HuaweiCloudCsmsSecretReference,
    ) -> Result<Zeroizing<Vec<u8>>, AttemptError> {
        let token = self
            .authentication
            .x_auth_token()
            .map_err(map_token_error)?;
        if token.is_empty()
            || token.len() > MAX_IAM_TOKEN_BYTES
            || token.bytes().any(|value| !value.is_ascii_graphic())
        {
            return Err(AttemptError::rejected());
        }
        let authorization = HeaderValue::from_str(&token).map_err(|_| AttemptError::rejected())?;
        let url = format!(
            "{}/v1/{}/secrets/{}/versions/{}",
            self.endpoint,
            project_id,
            reference.secret_name(),
            reference.version_id(),
        );
        let response = self
            .client
            .get(url)
            .header(X_AUTH_TOKEN, authorization)
            .header(ACCEPT, "application/json")
            .header(CACHE_CONTROL, "no-store")
            .header(USER_AGENT, "Superconnect-License-Service/1")
            .send()
            .map_err(|_| AttemptError::unavailable(Duration::from_secs(1)))?;
        classify_response(response)
    }
}

pub fn new_huawei_cloud_csms_secret_provider<A: HuaweiCloudCsmsIamTokenProvider>(
    configuration: HuaweiCloudCsmsConfiguration,
    authentication: A,
) -> Result<
    HuaweiCloudCsmsSecretProvider<HuaweiCloudCsmsHttpTransport<A>>,
    HuaweiCloudCsmsHttpConfigurationError,
> {
    let transport =
        HuaweiCloudCsmsHttpTransport::new(configuration.endpoint().to_owned(), authentication)?;
    Ok(HuaweiCloudCsmsSecretProvider::from_transport(
        configuration,
        transport,
    ))
}

struct AttemptError {
    error: HuaweiCloudCsmsTransportError,
    retry_after: Duration,
}

impl AttemptError {
    fn unavailable(retry_after: Duration) -> Self {
        Self {
            error: HuaweiCloudCsmsTransportError::Unavailable,
            retry_after,
        }
    }

    fn rejected() -> Self {
        Self {
            error: HuaweiCloudCsmsTransportError::Rejected,
            retry_after: Duration::ZERO,
        }
    }
}

fn classify_response(response: Response) -> Result<Zeroizing<Vec<u8>>, AttemptError> {
    match response.status() {
        StatusCode::OK => read_response(response),
        StatusCode::UNAUTHORIZED
        | StatusCode::TOO_MANY_REQUESTS
        | StatusCode::INTERNAL_SERVER_ERROR
        | StatusCode::SERVICE_UNAVAILABLE => Err(AttemptError::unavailable(Duration::from_secs(1))),
        StatusCode::BAD_GATEWAY | StatusCode::GATEWAY_TIMEOUT => {
            Err(AttemptError::unavailable(Duration::from_secs(5)))
        }
        _ => Err(AttemptError::rejected()),
    }
}

fn read_response(mut response: Response) -> Result<Zeroizing<Vec<u8>>, AttemptError> {
    let content_types = response.headers().get_all(CONTENT_TYPE);
    if content_types.iter().count() != 1
        || !content_types
            .iter()
            .next()
            .and_then(|value| value.to_str().ok())
            .is_some_and(is_json_content_type)
    {
        return Err(AttemptError::rejected());
    }
    let content_lengths = response.headers().get_all(CONTENT_LENGTH);
    if content_lengths.iter().count() > 1 {
        return Err(AttemptError::rejected());
    }
    if let Some(value) = content_lengths.iter().next() {
        let length = value
            .to_str()
            .ok()
            .and_then(|value| value.parse::<usize>().ok())
            .ok_or_else(AttemptError::rejected)?;
        if length > MAX_RESPONSE_BYTES {
            return Err(AttemptError::rejected());
        }
    }
    let mut body = Zeroizing::new(Vec::with_capacity(4096));
    response
        .by_ref()
        .take((MAX_RESPONSE_BYTES + 1) as u64)
        .read_to_end(&mut body)
        .map_err(|_| AttemptError::unavailable(Duration::from_secs(1)))?;
    if body.is_empty() || body.len() > MAX_RESPONSE_BYTES {
        return Err(AttemptError::rejected());
    }
    Ok(body)
}

fn is_json_content_type(value: &str) -> bool {
    value
        .split(';')
        .next()
        .is_some_and(|media_type| media_type.trim().eq_ignore_ascii_case("application/json"))
}

fn map_token_error(error: HuaweiCloudCsmsIamTokenError) -> AttemptError {
    match error {
        HuaweiCloudCsmsIamTokenError::Unavailable => {
            AttemptError::unavailable(Duration::from_secs(1))
        }
        HuaweiCloudCsmsIamTokenError::Rejected => AttemptError::rejected(),
    }
}
