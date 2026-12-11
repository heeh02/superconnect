//! Verify AppGallery's signed PurchaseOrderPayload before semantic Store admission.

use super::app_gallery_jws::{
    verify_app_gallery_jws, AppGalleryJwsTrustAnchor, MAX_COMPACT_JWS_BYTES,
};
use crate::store_validation::{
    AppGalleryApplication, AppGalleryOrderClaims, AppGalleryOrderQuery, AppGalleryOrderVerifier,
    AppGalleryPurchaseState, StoreEnvironment, StoreProductKind, StoreValidationError,
};
use serde::Deserialize;
use zeroize::Zeroize;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AppGalleryProviderError {
    Rejected,
    Unavailable,
}

pub struct AppGalleryProviderResponse {
    jws_purchase_order: String,
    authenticated_query_time_unix_seconds: u64,
    application: AppGalleryApplication,
    expected_application_id: String,
}

impl AppGalleryProviderResponse {
    pub fn from_authenticated_query(
        jws_purchase_order: String,
        authenticated_query_time_unix_seconds: u64,
        application: AppGalleryApplication,
        expected_application_id: String,
    ) -> Result<Self, AppGalleryProviderError> {
        if jws_purchase_order.is_empty()
            || jws_purchase_order.len() > MAX_COMPACT_JWS_BYTES
            || jws_purchase_order.chars().any(char::is_whitespace)
            || authenticated_query_time_unix_seconds == 0
            || !valid_identifier(&expected_application_id, 256)
        {
            return Err(AppGalleryProviderError::Rejected);
        }
        Ok(Self {
            jws_purchase_order,
            authenticated_query_time_unix_seconds,
            application,
            expected_application_id,
        })
    }
}

impl Drop for AppGalleryProviderResponse {
    fn drop(&mut self) {
        self.jws_purchase_order.zeroize();
        self.expected_application_id.zeroize();
    }
}

pub trait AppGalleryProviderTransport: Send + Sync + 'static {
    /// Query the latest provider order over authenticated HTTPS. Network/auth/status/MIME failures
    /// return `Unavailable`; a provider-level rejection returns `Rejected`.
    fn query_latest_order(
        &self,
        query: &AppGalleryOrderQuery<'_>,
    ) -> Result<AppGalleryProviderResponse, AppGalleryProviderError>;
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AppGallerySignedOrderGatewayError {
    Configuration,
}

pub struct AppGallerySignedOrderGateway<T> {
    transport: T,
    trust_anchor: AppGalleryJwsTrustAnchor,
}

impl<T> AppGallerySignedOrderGateway<T> {
    pub fn new(
        transport: T,
        trust_anchor: AppGalleryJwsTrustAnchor,
    ) -> Result<Self, AppGallerySignedOrderGatewayError> {
        Ok(Self {
            transport,
            trust_anchor,
        })
    }
}

impl<T: AppGalleryProviderTransport> AppGalleryOrderVerifier for AppGallerySignedOrderGateway<T> {
    fn verify_order(
        &self,
        query: &AppGalleryOrderQuery<'_>,
    ) -> Result<AppGalleryOrderClaims, StoreValidationError> {
        let response = self
            .transport
            .query_latest_order(query)
            .map_err(|error| match error {
                AppGalleryProviderError::Rejected => StoreValidationError::Authority,
                AppGalleryProviderError::Unavailable => StoreValidationError::Unavailable,
            })?;
        let verified = verify_app_gallery_jws(
            &response.jws_purchase_order,
            &self.trust_anchor,
            response.authenticated_query_time_unix_seconds,
        )?;
        let mut claims: PurchaseOrderPayload = serde_json::from_slice(&verified.payload)
            .map_err(|_| StoreValidationError::Authority)?;
        let authority_response_sha256 = verified.digest;
        if response.application != query.application
            || claims.application_id != response.expected_application_id
        {
            return Err(StoreValidationError::Application);
        }
        let environment = match claims.environment.as_str() {
            "NORMAL" => StoreEnvironment::Production,
            "SANDBOX" => StoreEnvironment::Sandbox,
            _ => return Err(StoreValidationError::Environment),
        };
        if claims.country_code != "CN" {
            return Err(StoreValidationError::Environment);
        }
        let product_kind = match claims.product_type.as_u64()? {
            1 => StoreProductKind::NonConsumable,
            0 => StoreProductKind::Consumable,
            _ => StoreProductKind::Subscription,
        };
        let signed_time_ms = claims.signed_time.as_u64()?;
        let purchase_time_ms = claims.purchase_time.as_u64()?;
        let observed_at_unix_seconds = signed_time_ms / 1000;
        if observed_at_unix_seconds == 0
            || purchase_time_ms == 0
            || purchase_time_ms > signed_time_ms
            || observed_at_unix_seconds
                > response
                    .authenticated_query_time_unix_seconds
                    .saturating_add(5 * 60)
            || claims
                .quantity
                .as_ref()
                .is_some_and(|value| value.as_u64() != Ok(1))
        {
            return Err(StoreValidationError::Time);
        }
        let state = match (
            claims.purchase_order_revocation_reason_code.as_ref(),
            claims.revocation_time.as_ref(),
        ) {
            (None, None) => AppGalleryPurchaseState::Purchased,
            (Some(reason), Some(time)) => {
                let revocation_time_ms = time.as_u64()?;
                if revocation_time_ms < purchase_time_ms || revocation_time_ms > signed_time_ms {
                    return Err(StoreValidationError::Time);
                }
                match reason.as_str() {
                    "0" => AppGalleryPurchaseState::Cancelled,
                    "1" => AppGalleryPurchaseState::Refunded,
                    _ => return Err(StoreValidationError::Authority),
                }
            }
            _ => return Err(StoreValidationError::Time),
        };
        Ok(AppGalleryOrderClaims {
            environment,
            application: response.application,
            purchase_token: std::mem::take(&mut claims.purchase_token),
            purchase_order_id: std::mem::take(&mut claims.purchase_order_id),
            product_id: std::mem::take(&mut claims.product_id),
            product_kind,
            account_binding: std::mem::take(&mut claims.developer_payload),
            currency: std::mem::take(&mut claims.currency),
            price_minor: claims.price.as_u32()?,
            state,
            authority_sequence: signed_time_ms,
            observed_at_unix_seconds,
            authority_response_sha256,
        })
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PurchaseOrderPayload {
    environment: String,
    purchase_order_id: String,
    purchase_token: String,
    application_id: String,
    product_id: String,
    product_type: IntegerValue,
    purchase_time: IntegerValue,
    price: IntegerValue,
    currency: String,
    country_code: String,
    developer_payload: String,
    signed_time: IntegerValue,
    #[serde(default)]
    quantity: Option<IntegerValue>,
    #[serde(default)]
    purchase_order_revocation_reason_code: Option<String>,
    #[serde(default)]
    revocation_time: Option<IntegerValue>,
}

impl Drop for PurchaseOrderPayload {
    fn drop(&mut self) {
        self.environment.zeroize();
        self.purchase_order_id.zeroize();
        self.purchase_token.zeroize();
        self.application_id.zeroize();
        self.product_id.zeroize();
        self.currency.zeroize();
        self.country_code.zeroize();
        self.developer_payload.zeroize();
        if let Some(reason) = self.purchase_order_revocation_reason_code.as_mut() {
            reason.zeroize();
        }
    }
}

#[derive(Deserialize)]
#[serde(untagged)]
enum IntegerValue {
    Number(u64),
    String(String),
}

impl IntegerValue {
    fn as_u64(&self) -> Result<u64, StoreValidationError> {
        match self {
            Self::Number(value) => Ok(*value),
            Self::String(value)
                if !value.is_empty() && value.bytes().all(|byte| byte.is_ascii_digit()) =>
            {
                value.parse().map_err(|_| StoreValidationError::Authority)
            }
            Self::String(_) => Err(StoreValidationError::Authority),
        }
    }

    fn as_u32(&self) -> Result<u32, StoreValidationError> {
        u32::try_from(self.as_u64()?).map_err(|_| StoreValidationError::Price)
    }
}

fn valid_identifier(value: &str, maximum: usize) -> bool {
    !value.is_empty()
        && value.len() <= maximum
        && value.chars().all(|character| !character.is_control())
}
