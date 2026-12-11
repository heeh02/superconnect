//! Fixed Resend transactional email delivery for passwordless account activation.

use super::owner::{EmailCodeDelivery, EmailCodeDeliveryError};
use super::wire::normalize_email;
use reqwest::blocking::Client;
use reqwest::header::{
    HeaderValue, ACCEPT, AUTHORIZATION, CACHE_CONTROL, CONTENT_TYPE, USER_AGENT,
};
use reqwest::redirect::Policy;
use reqwest::StatusCode;
use serde::Serialize;
use std::time::Duration;
use zeroize::{Zeroize, Zeroizing};

const RESEND_EMAILS_URL: &str = "https://api.resend.com/emails";
const RESEND_USER_AGENT: &str = "Superconnect-License-Service/1";
const MAX_API_KEY_BYTES: usize = 512;
const MAX_SENDER_NAME_BYTES: usize = 128;
const MAX_REQUEST_BYTES: usize = 16 * 1024;
const SUBJECT: &str = "Superconnect 验证码 / Verification code";

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ResendConfigurationError {
    InvalidCredential,
    InvalidSender,
    HttpClient,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ResendTransportError {
    Unavailable,
    Rejected,
}

/// Server-only Resend API-key owner. The key is never exposed as a claim, response or log field.
pub struct ResendApiCredential {
    api_key: Zeroizing<String>,
}

impl ResendApiCredential {
    pub fn from_api_key(api_key: String) -> Result<Self, ResendConfigurationError> {
        if !api_key.starts_with("re_")
            || api_key.len() > MAX_API_KEY_BYTES
            || !api_key.is_ascii()
            || !api_key.bytes().all(|byte| byte.is_ascii_graphic())
        {
            return Err(ResendConfigurationError::InvalidCredential);
        }
        Ok(Self {
            api_key: Zeroizing::new(api_key),
        })
    }

    fn as_str(&self) -> &str {
        &self.api_key
    }
}

impl Drop for ResendApiCredential {
    fn drop(&mut self) {
        self.api_key.zeroize();
    }
}

/// Small test seam for the concrete Resend effect. Production uses
/// [`ResendEmailHttpTransport`]; this trait does not select another provider.
pub trait ResendEmailTransport: Send + Sync + 'static {
    fn send_json(&self, body: &[u8]) -> Result<(), ResendTransportError>;
}

/// Concrete HTTPS transport for `POST https://api.resend.com/emails`.
pub struct ResendEmailHttpTransport {
    client: Client,
    credential: ResendApiCredential,
}

impl ResendEmailHttpTransport {
    pub fn new(credential: ResendApiCredential) -> Result<Self, ResendConfigurationError> {
        let client = Client::builder()
            .https_only(true)
            .redirect(Policy::none())
            .no_proxy()
            .connect_timeout(Duration::from_secs(10))
            .timeout(Duration::from_secs(20))
            .pool_max_idle_per_host(1)
            .build()
            .map_err(|_| ResendConfigurationError::HttpClient)?;
        Ok(Self { client, credential })
    }
}

impl ResendEmailTransport for ResendEmailHttpTransport {
    fn send_json(&self, body: &[u8]) -> Result<(), ResendTransportError> {
        if body.is_empty() || body.len() > MAX_REQUEST_BYTES {
            return Err(ResendTransportError::Rejected);
        }
        let authorization = Zeroizing::new(format!("Bearer {}", self.credential.as_str()));
        let authorization =
            HeaderValue::from_str(&authorization).map_err(|_| ResendTransportError::Rejected)?;
        let response = self
            .client
            .post(RESEND_EMAILS_URL)
            .header(AUTHORIZATION, authorization)
            .header(CONTENT_TYPE, "application/json")
            .header(ACCEPT, "application/json")
            .header(CACHE_CONTROL, "no-store")
            .header(USER_AGENT, RESEND_USER_AGENT)
            .body(body.to_vec())
            .send()
            .map_err(|_| ResendTransportError::Unavailable)?;
        match response.status() {
            StatusCode::OK => Ok(()),
            StatusCode::TOO_MANY_REQUESTS => Err(ResendTransportError::Unavailable),
            status if status.is_client_error() => Err(ResendTransportError::Rejected),
            _ => Err(ResendTransportError::Unavailable),
        }
    }
}

/// Resend-backed implementation of the existing email-code delivery effect.
pub struct ResendEmailDelivery<T> {
    transport: T,
    from: String,
}

impl ResendEmailDelivery<ResendEmailHttpTransport> {
    pub fn new(
        credential: ResendApiCredential,
        sender_address: String,
        sender_name: String,
    ) -> Result<Self, ResendConfigurationError> {
        Self::with_transport(
            ResendEmailHttpTransport::new(credential)?,
            sender_address,
            sender_name,
        )
    }
}

impl<T> ResendEmailDelivery<T> {
    pub fn with_transport(
        transport: T,
        sender_address: String,
        sender_name: String,
    ) -> Result<Self, ResendConfigurationError> {
        let sender_address = normalize_email(&sender_address)
            .map_err(|_| ResendConfigurationError::InvalidSender)?;
        if sender_name.is_empty()
            || sender_name.len() > MAX_SENDER_NAME_BYTES
            || sender_name
                .chars()
                .any(|character| character.is_control() || matches!(character, '<' | '>'))
        {
            return Err(ResendConfigurationError::InvalidSender);
        }
        Ok(Self {
            transport,
            from: format!("{sender_name} <{sender_address}>"),
        })
    }
}

impl<T: ResendEmailTransport> EmailCodeDelivery for ResendEmailDelivery<T> {
    fn deliver_code(
        &mut self,
        email: &str,
        code: &str,
        expires_at_unix_seconds: u64,
    ) -> Result<(), EmailCodeDeliveryError> {
        let recipient =
            Zeroizing::new(normalize_email(email).map_err(|_| EmailCodeDeliveryError::Rejected)?);
        if code.len() != 6
            || !code.bytes().all(|byte| byte.is_ascii_digit())
            || expires_at_unix_seconds == 0
        {
            return Err(EmailCodeDeliveryError::Rejected);
        }
        let text = Zeroizing::new(format!(
            "Superconnect 邮箱验证码 / Email verification code\n验证码 / Code: {code}\n该验证码将在 10 分钟内过期。 / This code expires in 10 minutes.\n请勿分享此验证码。 / Do not share this code."
        ));
        let payload = ResendEmailPayload {
            from: &self.from,
            to: [recipient.as_str()],
            subject: SUBJECT,
            text: text.as_str(),
        };
        let body = Zeroizing::new(
            serde_json::to_vec(&payload).map_err(|_| EmailCodeDeliveryError::Unavailable)?,
        );
        self.transport
            .send_json(&body)
            .map_err(|error| match error {
                ResendTransportError::Unavailable => EmailCodeDeliveryError::Unavailable,
                ResendTransportError::Rejected => EmailCodeDeliveryError::Rejected,
            })
    }
}

#[derive(Serialize)]
struct ResendEmailPayload<'a> {
    from: &'a str,
    to: [&'a str; 1],
    subject: &'static str,
    text: &'a str,
}
