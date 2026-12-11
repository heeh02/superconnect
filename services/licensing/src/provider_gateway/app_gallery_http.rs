//! AppGallery China order-status HTTPS transport and ES256 request authentication.

use super::{AppGalleryProviderError, AppGalleryProviderResponse, AppGalleryProviderTransport};
use crate::http_server::{SystemUnixClock, UnixClock};
use crate::store_validation::{AppGalleryApplication, AppGalleryOrderQuery};
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use p256::ecdsa::signature::Signer as _;
use p256::ecdsa::{Signature, SigningKey};
use p256::pkcs8::DecodePrivateKey;
use reqwest::blocking::{Client, Response};
use reqwest::header::{
    ACCEPT, AUTHORIZATION, CACHE_CONTROL, CONTENT_LENGTH, CONTENT_TYPE, USER_AGENT,
};
use reqwest::redirect::Policy;
use reqwest::StatusCode;
use serde::de::{IgnoredAny, MapAccess, Visitor};
use serde::{Deserialize, Deserializer, Serialize};
use sha2::{Digest, Sha256};
use std::fmt;
use std::io::Read;
use std::time::Duration;
use zeroize::{Zeroize, Zeroizing};

const CHINA_ORDER_STATUS_URL: &str =
    "https://iap.cloud.huawei.com/order/harmony/v1/application/order/status/query";
const REQUEST_LIMIT_BYTES: usize = 1024;
const RESPONSE_LIMIT_BYTES: usize = 64 * 1024;
const JWT_LIFETIME_SECONDS: u64 = 5 * 60;
const MAX_ISSUER_ID_BYTES: usize = 256;
const MAX_APPLICATION_ID_BYTES: usize = 256;
const MAX_KEY_ID_BYTES: usize = 128;
const MAX_PROVIDER_MESSAGE_BYTES: usize = 1024;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AppGallerySiteTransportError {
    Configuration,
}

pub struct AppGalleryJwtCredential {
    application: AppGalleryApplication,
    issuer_id: String,
    application_id: String,
    key_id: String,
    signing_key: SigningKey,
}

impl AppGalleryJwtCredential {
    /// Parse the AppGallery Connect `.p8` private key. The supplied DER owner is overwritten on
    /// every return path; the parsed P-256 signing key owns the remaining secret material.
    pub fn from_pkcs8_der(
        application: AppGalleryApplication,
        issuer_id: String,
        application_id: String,
        key_id: String,
        private_key_pkcs8_der: Vec<u8>,
    ) -> Result<Self, AppGallerySiteTransportError> {
        if !valid_identifier(&issuer_id, MAX_ISSUER_ID_BYTES)
            || !valid_identifier(&application_id, MAX_APPLICATION_ID_BYTES)
            || !valid_identifier(&key_id, MAX_KEY_ID_BYTES)
        {
            return Err(AppGallerySiteTransportError::Configuration);
        }
        let private_key_pkcs8_der = Zeroizing::new(private_key_pkcs8_der);
        let secret_key = p256::SecretKey::from_pkcs8_der(private_key_pkcs8_der.as_slice())
            .map_err(|_| AppGallerySiteTransportError::Configuration)?;
        Ok(Self {
            application,
            issuer_id,
            application_id,
            key_id,
            signing_key: SigningKey::from(secret_key),
        })
    }

    fn authorization_token(
        &self,
        request_body: &[u8],
        issued_at_unix_seconds: u64,
    ) -> Result<Zeroizing<String>, AppGalleryProviderError> {
        if request_body.is_empty()
            || request_body.len() > REQUEST_LIMIT_BYTES
            || issued_at_unix_seconds == 0
        {
            return Err(AppGalleryProviderError::Unavailable);
        }
        let expires_at = issued_at_unix_seconds
            .checked_add(JWT_LIFETIME_SECONDS)
            .ok_or(AppGalleryProviderError::Unavailable)?;
        let digest = sha256_hex(request_body);
        let protected = serde_json::to_vec(&JwtHeader {
            algorithm: "ES256",
            token_type: "JWT",
            key_id: &self.key_id,
        })
        .map_err(|_| AppGalleryProviderError::Unavailable)?;
        let payload = serde_json::to_vec(&JwtPayload {
            issuer: &self.issuer_id,
            audience: "iap-v1",
            issued_at_unix_seconds,
            expires_at_unix_seconds: expires_at,
            application_id: &self.application_id,
            digest: &digest,
        })
        .map_err(|_| AppGalleryProviderError::Unavailable)?;
        let signing_input = Zeroizing::new(format!(
            "{}.{}",
            URL_SAFE_NO_PAD.encode(protected),
            URL_SAFE_NO_PAD.encode(payload)
        ));
        let signature: Signature = self.signing_key.sign(signing_input.as_bytes());
        Ok(Zeroizing::new(format!(
            "{}.{}",
            signing_input.as_str(),
            URL_SAFE_NO_PAD.encode(signature.to_bytes())
        )))
    }
}

impl Drop for AppGalleryJwtCredential {
    fn drop(&mut self) {
        self.issuer_id.zeroize();
        self.application_id.zeroize();
        self.key_id.zeroize();
    }
}

pub struct AppGallerySiteTransport<C = SystemUnixClock> {
    client: Client,
    credential: AppGalleryJwtCredential,
    clock: C,
}

impl AppGallerySiteTransport<SystemUnixClock> {
    pub fn china(
        credential: AppGalleryJwtCredential,
    ) -> Result<Self, AppGallerySiteTransportError> {
        Self::china_with_clock(credential, SystemUnixClock)
    }
}

impl<C: UnixClock> AppGallerySiteTransport<C> {
    pub fn china_with_clock(
        credential: AppGalleryJwtCredential,
        clock: C,
    ) -> Result<Self, AppGallerySiteTransportError> {
        let client = Client::builder()
            .https_only(true)
            .redirect(Policy::none())
            .no_proxy()
            .connect_timeout(Duration::from_secs(10))
            .timeout(Duration::from_secs(20))
            .pool_max_idle_per_host(2)
            .build()
            .map_err(|_| AppGallerySiteTransportError::Configuration)?;
        Ok(Self {
            client,
            credential,
            clock,
        })
    }
}

impl<C: UnixClock> AppGalleryProviderTransport for AppGallerySiteTransport<C> {
    fn query_latest_order(
        &self,
        query: &AppGalleryOrderQuery<'_>,
    ) -> Result<AppGalleryProviderResponse, AppGalleryProviderError> {
        if query.application != self.credential.application
            || !valid_identifier(query.purchase_order_id, 256)
            || !valid_identifier(query.purchase_token, 256)
        {
            return Err(AppGalleryProviderError::Rejected);
        }
        let body = Zeroizing::new(
            serde_json::to_vec(&OrderStatusRequest {
                purchase_order_id: query.purchase_order_id,
                purchase_token: query.purchase_token,
            })
            .map_err(|_| AppGalleryProviderError::Rejected)?,
        );
        if body.is_empty() || body.len() > REQUEST_LIMIT_BYTES {
            return Err(AppGalleryProviderError::Rejected);
        }
        let issued_at = self
            .clock
            .now_unix_seconds()
            .map_err(|_| AppGalleryProviderError::Unavailable)?;
        let jwt = self.credential.authorization_token(&body, issued_at)?;
        let authorization = Zeroizing::new(format!("Bearer {}", jwt.as_str()));
        let response = self
            .client
            .post(CHINA_ORDER_STATUS_URL)
            .header(CONTENT_TYPE, "application/json;charset=UTF-8")
            .header(ACCEPT, "application/json")
            .header(CACHE_CONTROL, "no-store")
            .header(USER_AGENT, "Superconnect-License-Service/1")
            .header(AUTHORIZATION, authorization.as_str())
            .body(body.as_slice().to_vec())
            .send()
            .map_err(|_| AppGalleryProviderError::Unavailable)?;
        let authenticated_query_time = self
            .clock
            .now_unix_seconds()
            .map_err(|_| AppGalleryProviderError::Unavailable)?;
        let jws_purchase_order = read_order_status_response(response)?;
        AppGalleryProviderResponse::from_authenticated_query(
            jws_purchase_order,
            authenticated_query_time,
            self.credential.application,
            self.credential.application_id.clone(),
        )
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct OrderStatusRequest<'a> {
    purchase_order_id: &'a str,
    purchase_token: &'a str,
}

#[derive(Serialize)]
struct JwtHeader<'a> {
    #[serde(rename = "alg")]
    algorithm: &'static str,
    #[serde(rename = "typ")]
    token_type: &'static str,
    #[serde(rename = "kid")]
    key_id: &'a str,
}

#[derive(Serialize)]
struct JwtPayload<'a> {
    #[serde(rename = "iss")]
    issuer: &'a str,
    #[serde(rename = "aud")]
    audience: &'static str,
    #[serde(rename = "iat")]
    issued_at_unix_seconds: u64,
    #[serde(rename = "exp")]
    expires_at_unix_seconds: u64,
    #[serde(rename = "aid")]
    application_id: &'a str,
    digest: &'a str,
}

fn read_order_status_response(mut response: Response) -> Result<String, AppGalleryProviderError> {
    if response.status() != StatusCode::OK {
        return Err(AppGalleryProviderError::Unavailable);
    }
    let content_types = response.headers().get_all(CONTENT_TYPE);
    if content_types.iter().count() != 1
        || !content_types
            .iter()
            .next()
            .and_then(|value| value.to_str().ok())
            .is_some_and(is_json_content_type)
    {
        return Err(AppGalleryProviderError::Unavailable);
    }
    let content_lengths = response.headers().get_all(CONTENT_LENGTH);
    if content_lengths.iter().count() > 1 {
        return Err(AppGalleryProviderError::Unavailable);
    }
    if let Some(value) = content_lengths.iter().next() {
        let length = value
            .to_str()
            .ok()
            .and_then(|value| value.parse::<usize>().ok())
            .ok_or(AppGalleryProviderError::Unavailable)?;
        if length > RESPONSE_LIMIT_BYTES {
            return Err(AppGalleryProviderError::Unavailable);
        }
    }
    let mut body = Zeroizing::new(Vec::with_capacity(4096));
    response
        .by_ref()
        .take((RESPONSE_LIMIT_BYTES + 1) as u64)
        .read_to_end(&mut body)
        .map_err(|_| AppGalleryProviderError::Unavailable)?;
    if body.is_empty() || body.len() > RESPONSE_LIMIT_BYTES {
        return Err(AppGalleryProviderError::Unavailable);
    }
    decode_order_status_response(&body)
}

fn decode_order_status_response(bytes: &[u8]) -> Result<String, AppGalleryProviderError> {
    let mut response: OrderStatusResponse =
        serde_json::from_slice(bytes).map_err(|_| AppGalleryProviderError::Rejected)?;
    if !valid_identifier(&response.response_code, 32)
        || response
            .response_message
            .as_ref()
            .is_some_and(|value| !valid_text(value, MAX_PROVIDER_MESSAGE_BYTES))
        || response.response_code != "0"
    {
        return Err(AppGalleryProviderError::Rejected);
    }
    let jws = response
        .jws_purchase_order
        .take()
        .ok_or(AppGalleryProviderError::Rejected)?;
    if jws.is_empty() || jws.len() > 16 * 1024 || jws.chars().any(char::is_whitespace) {
        return Err(AppGalleryProviderError::Rejected);
    }
    Ok(jws)
}

struct OrderStatusResponse {
    response_code: String,
    response_message: Option<String>,
    jws_purchase_order: Option<String>,
}

impl Drop for OrderStatusResponse {
    fn drop(&mut self) {
        self.response_code.zeroize();
        if let Some(value) = self.response_message.as_mut() {
            value.zeroize();
        }
        if let Some(value) = self.jws_purchase_order.as_mut() {
            value.zeroize();
        }
    }
}

impl<'de> Deserialize<'de> for OrderStatusResponse {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: Deserializer<'de>,
    {
        struct ResponseVisitor;

        impl<'de> Visitor<'de> for ResponseVisitor {
            type Value = OrderStatusResponse;

            fn expecting(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
                formatter.write_str("an AppGallery order-status response object")
            }

            fn visit_map<M>(self, mut map: M) -> Result<Self::Value, M::Error>
            where
                M: MapAccess<'de>,
            {
                let mut response_code = None;
                let mut response_message = None;
                let mut response_message_seen = false;
                let mut jws_purchase_order = None;
                let mut jws_purchase_order_seen = false;
                while let Some(key) = map.next_key::<String>()? {
                    match key.as_str() {
                        "responseCode" if response_code.is_none() => {
                            response_code = Some(map.next_value()?);
                        }
                        "responseCode" => {
                            return Err(serde::de::Error::duplicate_field("responseCode"))
                        }
                        "responseMessage" if !response_message_seen => {
                            response_message_seen = true;
                            response_message = Some(map.next_value()?);
                        }
                        "responseMessage" => {
                            return Err(serde::de::Error::duplicate_field("responseMessage"));
                        }
                        "jwsPurchaseOrder" if !jws_purchase_order_seen => {
                            jws_purchase_order_seen = true;
                            jws_purchase_order = Some(map.next_value()?);
                        }
                        "jwsPurchaseOrder" => {
                            return Err(serde::de::Error::duplicate_field("jwsPurchaseOrder"));
                        }
                        _ => {
                            map.next_value::<IgnoredAny>()?;
                        }
                    }
                }
                Ok(OrderStatusResponse {
                    response_code: response_code
                        .ok_or_else(|| serde::de::Error::missing_field("responseCode"))?,
                    response_message,
                    jws_purchase_order,
                })
            }
        }

        deserializer.deserialize_map(ResponseVisitor)
    }
}

fn is_json_content_type(value: &str) -> bool {
    value
        .split(';')
        .next()
        .is_some_and(|media_type| media_type.trim().eq_ignore_ascii_case("application/json"))
}

fn sha256_hex(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let digest = Sha256::digest(bytes);
    let mut output = String::with_capacity(64);
    for byte in digest {
        output.push(HEX[(byte >> 4) as usize] as char);
        output.push(HEX[(byte & 0x0f) as usize] as char);
    }
    output
}

fn valid_identifier(value: &str, maximum: usize) -> bool {
    !value.is_empty()
        && value.len() <= maximum
        && value.chars().all(|character| !character.is_control())
}

fn valid_text(value: &str, maximum: usize) -> bool {
    value.len() <= maximum
        && value
            .chars()
            .all(|character| character == '\n' || !character.is_control())
}

#[cfg(test)]
#[path = "app_gallery_http_tests.rs"]
mod tests;
