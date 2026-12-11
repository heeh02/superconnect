//! Fixed live Paddle transaction HTTP transport.

use super::paddle::{
    valid_paddle_id, PaddleApiEnvironment, PaddleConfigurationError, PaddleTransactionTransport,
    PaddleTransactionTransportError,
};
use reqwest::blocking::{Client, Response};
use reqwest::header::{
    HeaderValue, ACCEPT, AUTHORIZATION, CACHE_CONTROL, CONTENT_LENGTH, CONTENT_TYPE, USER_AGENT,
};
use reqwest::redirect::Policy;
use reqwest::StatusCode;
use std::io::Read;
use std::time::Duration;
use zeroize::{Zeroize, Zeroizing};

const LIVE_API_BASE_URL: &str = "https://api.paddle.com";
const SANDBOX_API_BASE_URL: &str = "https://sandbox-api.paddle.com";
const PADDLE_VERSION: &str = "1";
const PADDLE_VERSION_HEADER: &str = "Paddle-Version";
const MAX_API_KEY_BYTES: usize = 512;
const MAX_RESPONSE_BYTES: usize = 256 * 1024;
const MAX_TRANSACTION_ID_BYTES: usize = 64;

/// Server-only Paddle API key owner. The key is never exposed through a public accessor or claim.
pub struct PaddleApiCredential {
    api_key: Zeroizing<String>,
}

impl PaddleApiCredential {
    pub fn from_api_key(api_key: String) -> Result<Self, PaddleConfigurationError> {
        if api_key.is_empty()
            || api_key.len() > MAX_API_KEY_BYTES
            || !api_key.is_ascii()
            || !api_key.bytes().all(|byte| byte.is_ascii_graphic())
        {
            return Err(PaddleConfigurationError::InvalidCredential);
        }
        Ok(Self {
            api_key: Zeroizing::new(api_key),
        })
    }

    fn as_str(&self) -> &str {
        &self.api_key
    }
}

impl Drop for PaddleApiCredential {
    fn drop(&mut self) {
        self.api_key.zeroize();
    }
}

/// Fixed live Paddle transaction transport. Tests inject `PaddleTransactionTransport` instead of
/// replacing the production URL or sending credentials to a local fixture.
pub struct PaddleTransactionHttpTransport {
    client: Client,
    credential: PaddleApiCredential,
    environment: PaddleApiEnvironment,
}

impl PaddleTransactionHttpTransport {
    pub fn new_live(credential: PaddleApiCredential) -> Result<Self, PaddleConfigurationError> {
        Self::new(PaddleApiEnvironment::Live, credential)
    }

    pub fn new_sandbox(credential: PaddleApiCredential) -> Result<Self, PaddleConfigurationError> {
        Self::new(PaddleApiEnvironment::Sandbox, credential)
    }

    fn new(
        environment: PaddleApiEnvironment,
        credential: PaddleApiCredential,
    ) -> Result<Self, PaddleConfigurationError> {
        let client = Client::builder()
            .https_only(true)
            .redirect(Policy::none())
            .no_proxy()
            .connect_timeout(Duration::from_secs(10))
            .timeout(Duration::from_secs(20))
            .pool_max_idle_per_host(1)
            .build()
            .map_err(|_| PaddleConfigurationError::HttpClient)?;
        Ok(Self {
            client,
            credential,
            environment,
        })
    }
}

impl PaddleTransactionTransport for PaddleTransactionHttpTransport {
    fn environment(&self) -> PaddleApiEnvironment {
        self.environment
    }

    fn get_transaction(
        &self,
        transaction_id: &str,
    ) -> Result<Zeroizing<Vec<u8>>, PaddleTransactionTransportError> {
        let url = transaction_url(self.environment, transaction_id)?;
        let authorization = Zeroizing::new(format!("Bearer {}", self.credential.as_str()));
        let authorization = HeaderValue::from_str(&authorization)
            .map_err(|_| PaddleTransactionTransportError::Rejected)?;
        let response = self
            .client
            .get(url)
            .header(AUTHORIZATION, authorization)
            .header(PADDLE_VERSION_HEADER, PADDLE_VERSION)
            .header(ACCEPT, "application/json")
            .header(CACHE_CONTROL, "no-store")
            .header(USER_AGENT, "Superconnect-License-Service/1")
            .send()
            .map_err(|_| PaddleTransactionTransportError::Unavailable)?;
        read_response(response)
    }
}

fn transaction_url(
    environment: PaddleApiEnvironment,
    transaction_id: &str,
) -> Result<String, PaddleTransactionTransportError> {
    if !valid_paddle_id(transaction_id, "txn_", MAX_TRANSACTION_ID_BYTES) {
        return Err(PaddleTransactionTransportError::Rejected);
    }
    let base_url = match environment {
        PaddleApiEnvironment::Live => LIVE_API_BASE_URL,
        PaddleApiEnvironment::Sandbox => SANDBOX_API_BASE_URL,
    };
    Ok(format!(
        "{base_url}/transactions/{transaction_id}?include=customer,adjustments"
    ))
}

fn read_response(
    mut response: Response,
) -> Result<Zeroizing<Vec<u8>>, PaddleTransactionTransportError> {
    match response.status() {
        StatusCode::OK => {}
        StatusCode::NOT_FOUND => return Err(PaddleTransactionTransportError::Rejected),
        _ => return Err(PaddleTransactionTransportError::Unavailable),
    }
    let content_types = response.headers().get_all(CONTENT_TYPE);
    if content_types.iter().count() != 1
        || !content_types
            .iter()
            .next()
            .and_then(|value| value.to_str().ok())
            .is_some_and(is_json_content_type)
    {
        return Err(PaddleTransactionTransportError::Rejected);
    }
    let content_lengths = response.headers().get_all(CONTENT_LENGTH);
    if content_lengths.iter().count() > 1 {
        return Err(PaddleTransactionTransportError::Rejected);
    }
    if let Some(value) = content_lengths.iter().next() {
        let length = value
            .to_str()
            .ok()
            .and_then(|value| value.parse::<usize>().ok())
            .ok_or(PaddleTransactionTransportError::Rejected)?;
        if length > MAX_RESPONSE_BYTES {
            return Err(PaddleTransactionTransportError::Rejected);
        }
    }
    let mut body = Zeroizing::new(Vec::with_capacity(4096));
    response
        .by_ref()
        .take((MAX_RESPONSE_BYTES + 1) as u64)
        .read_to_end(&mut body)
        .map_err(|_| PaddleTransactionTransportError::Unavailable)?;
    if body.is_empty() || body.len() > MAX_RESPONSE_BYTES {
        return Err(PaddleTransactionTransportError::Rejected);
    }
    Ok(body)
}

fn is_json_content_type(value: &str) -> bool {
    value
        .split(';')
        .next()
        .is_some_and(|media_type| media_type.trim().eq_ignore_ascii_case("application/json"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn live_transaction_endpoint_is_fixed_and_has_required_includes() {
        assert_eq!(
            transaction_url(
                PaddleApiEnvironment::Live,
                "txn_01h04vsbhqc62t8hmd4z3b578c"
            )
            .unwrap(),
            "https://api.paddle.com/transactions/txn_01h04vsbhqc62t8hmd4z3b578c?include=customer,adjustments"
        );
        assert_eq!(
            transaction_url(PaddleApiEnvironment::Sandbox, "txn_not-a-provider-id"),
            Err(PaddleTransactionTransportError::Rejected)
        );
        assert_eq!(
            transaction_url(
                PaddleApiEnvironment::Sandbox,
                "txn_01h04vsbhqc62t8hmd4z3b578c"
            )
            .unwrap(),
            "https://sandbox-api.paddle.com/transactions/txn_01h04vsbhqc62t8hmd4z3b578c?include=customer,adjustments"
        );
    }
}
