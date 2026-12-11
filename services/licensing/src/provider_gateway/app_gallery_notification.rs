//! Verify AppGallery v3 key-event notifications as refresh triggers, never as entitlement facts.

use super::app_gallery_jws::{verify_app_gallery_jws, AppGalleryJwsTrustAnchor};
use crate::store_validation::{AppGalleryApplication, StoreEnvironment, StoreValidationError};
use serde::Deserialize;
use zeroize::Zeroize;

const MAX_REQUEST_BYTES: usize = 64 * 1024;
const MAX_NOTIFICATION_ID_BYTES: usize = 256;
const MAX_IDENTIFIER_BYTES: usize = 256;
const MAX_NOTIFICATION_TYPE_BYTES: usize = 128;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct NotificationRequestWire {
    #[serde(rename = "jwsNotification")]
    jws_notification: String,
}

impl Drop for NotificationRequestWire {
    fn drop(&mut self) {
        self.jws_notification.zeroize();
    }
}

pub struct AppGalleryNotificationRequest {
    jws_notification: String,
}

impl AppGalleryNotificationRequest {
    pub fn decode(bytes: &[u8]) -> Result<Self, StoreValidationError> {
        if bytes.is_empty() || bytes.len() > MAX_REQUEST_BYTES {
            return Err(StoreValidationError::Identifier);
        }
        let mut wire: NotificationRequestWire =
            serde_json::from_slice(bytes).map_err(|_| StoreValidationError::Authority)?;
        if wire.jws_notification.is_empty()
            || wire.jws_notification.len() > MAX_REQUEST_BYTES
            || wire.jws_notification.chars().any(char::is_whitespace)
        {
            return Err(StoreValidationError::Authority);
        }
        Ok(Self {
            jws_notification: std::mem::take(&mut wire.jws_notification),
        })
    }
}

impl Drop for AppGalleryNotificationRequest {
    fn drop(&mut self) {
        self.jws_notification.zeroize();
    }
}

pub struct AppGalleryNotificationApplication {
    application: AppGalleryApplication,
    environment: StoreEnvironment,
    application_id: String,
    package_name: String,
}

impl AppGalleryNotificationApplication {
    pub fn new(
        application: AppGalleryApplication,
        environment: StoreEnvironment,
        application_id: String,
        package_name: String,
    ) -> Result<Self, StoreValidationError> {
        if !valid_identifier(&application_id, MAX_IDENTIFIER_BYTES)
            || !valid_identifier(&package_name, MAX_IDENTIFIER_BYTES)
        {
            return Err(StoreValidationError::Identifier);
        }
        Ok(Self {
            application,
            environment,
            application_id,
            package_name,
        })
    }
}

impl Drop for AppGalleryNotificationApplication {
    fn drop(&mut self) {
        self.application_id.zeroize();
        self.package_name.zeroize();
    }
}

pub struct AppGalleryNotificationVerifier {
    trust_anchor: AppGalleryJwsTrustAnchor,
    expected: AppGalleryNotificationApplication,
}

impl AppGalleryNotificationVerifier {
    pub fn new(
        trust_anchor: AppGalleryJwsTrustAnchor,
        expected: AppGalleryNotificationApplication,
    ) -> Self {
        Self {
            trust_anchor,
            expected,
        }
    }

    pub fn verify(
        &self,
        request: &AppGalleryNotificationRequest,
        authenticated_receive_time_unix_seconds: u64,
    ) -> Result<AppGalleryVerifiedNotification, StoreValidationError> {
        let verified = verify_app_gallery_jws(
            &request.jws_notification,
            &self.trust_anchor,
            authenticated_receive_time_unix_seconds,
        )?;
        let mut payload: NotificationPayload = serde_json::from_slice(&verified.payload)
            .map_err(|_| StoreValidationError::Authority)?;
        if payload.notification_version != "v3"
            || !valid_identifier(&payload.notification_request_id, MAX_NOTIFICATION_ID_BYTES)
            || !valid_identifier(&payload.notification_type, MAX_NOTIFICATION_TYPE_BYTES)
            || payload
                .notification_subtype
                .as_ref()
                .is_some_and(|value| !valid_identifier(value, MAX_NOTIFICATION_TYPE_BYTES))
            || payload.signed_time == 0
            || payload.signed_time / 1000
                > authenticated_receive_time_unix_seconds.saturating_add(5 * 60)
        {
            return Err(StoreValidationError::Time);
        }
        let environment = match payload.notification_meta_data.environment.as_str() {
            "NORMAL" => StoreEnvironment::Production,
            "SANDBOX" => StoreEnvironment::Sandbox,
            _ => return Err(StoreValidationError::Environment),
        };
        if environment != self.expected.environment {
            return Err(StoreValidationError::Environment);
        }
        if payload.notification_meta_data.application_id != self.expected.application_id
            || payload.notification_meta_data.package_name != self.expected.package_name
        {
            return Err(StoreValidationError::Application);
        }
        if payload.notification_type == "TEST" {
            if payload.notification_subtype.is_some() {
                return Err(StoreValidationError::Authority);
            }
            return Ok(AppGalleryVerifiedNotification::Test(
                AppGalleryNotificationProbe {
                    notification_request_id: std::mem::take(&mut payload.notification_request_id),
                    signed_time_millis: payload.signed_time,
                    authority_jws_sha256: verified.digest,
                },
            ));
        }
        if payload.notification_meta_data.product_type != 1 {
            return Err(StoreValidationError::ProductKind);
        }
        if !valid_identifier(
            &payload.notification_meta_data.purchase_token,
            MAX_IDENTIFIER_BYTES,
        ) || !valid_identifier(
            &payload.notification_meta_data.purchase_order_id,
            MAX_IDENTIFIER_BYTES,
        ) {
            return Err(StoreValidationError::Identifier);
        }
        Ok(AppGalleryVerifiedNotification::Refresh(
            AppGalleryOrderRefreshTrigger {
                application: self.expected.application,
                notification_request_id: std::mem::take(&mut payload.notification_request_id),
                notification_type: std::mem::take(&mut payload.notification_type),
                notification_subtype: payload.notification_subtype.take(),
                purchase_order_id: std::mem::take(
                    &mut payload.notification_meta_data.purchase_order_id,
                ),
                purchase_token: std::mem::take(&mut payload.notification_meta_data.purchase_token),
                signed_time_millis: payload.signed_time,
                authority_jws_sha256: verified.digest,
            },
        ))
    }
}

pub enum AppGalleryVerifiedNotification {
    /// A verified notification asks a durable worker to query Huawei for current order state. It is
    /// not a purchase/revocation event and cannot be applied to the ledger directly.
    Refresh(AppGalleryOrderRefreshTrigger),
    /// A signed AppGallery console probe. It verifies callback reachability but carries no order
    /// authority and must never alter grants.
    Test(AppGalleryNotificationProbe),
}

pub struct AppGalleryNotificationProbe {
    notification_request_id: String,
    signed_time_millis: u64,
    authority_jws_sha256: [u8; 32],
}

impl AppGalleryNotificationProbe {
    pub fn notification_request_id(&self) -> &str {
        &self.notification_request_id
    }

    pub fn signed_time_millis(&self) -> u64 {
        self.signed_time_millis
    }

    pub fn authority_jws_sha256(&self) -> &[u8; 32] {
        &self.authority_jws_sha256
    }
}

impl Drop for AppGalleryNotificationProbe {
    fn drop(&mut self) {
        self.notification_request_id.zeroize();
    }
}

pub struct AppGalleryOrderRefreshTrigger {
    application: AppGalleryApplication,
    notification_request_id: String,
    notification_type: String,
    notification_subtype: Option<String>,
    purchase_order_id: String,
    purchase_token: String,
    signed_time_millis: u64,
    authority_jws_sha256: [u8; 32],
}

pub(super) struct PersistedAppGalleryOrderRefreshTrigger {
    pub application: AppGalleryApplication,
    pub notification_request_id: String,
    pub notification_type: String,
    pub notification_subtype: Option<String>,
    pub purchase_order_id: String,
    pub purchase_token: String,
    pub signed_time_millis: u64,
    pub authority_jws_sha256: [u8; 32],
}

impl Drop for PersistedAppGalleryOrderRefreshTrigger {
    fn drop(&mut self) {
        self.notification_request_id.zeroize();
        self.notification_type.zeroize();
        if let Some(value) = self.notification_subtype.as_mut() {
            value.zeroize();
        }
        self.purchase_order_id.zeroize();
        self.purchase_token.zeroize();
    }
}

impl AppGalleryOrderRefreshTrigger {
    pub(super) fn from_persisted(
        mut value: PersistedAppGalleryOrderRefreshTrigger,
    ) -> Result<Self, StoreValidationError> {
        if !valid_identifier(&value.notification_request_id, MAX_NOTIFICATION_ID_BYTES)
            || !valid_identifier(&value.notification_type, MAX_NOTIFICATION_TYPE_BYTES)
            || value
                .notification_subtype
                .as_ref()
                .is_some_and(|value| !valid_identifier(value, MAX_NOTIFICATION_TYPE_BYTES))
            || !valid_identifier(&value.purchase_order_id, MAX_IDENTIFIER_BYTES)
            || !valid_identifier(&value.purchase_token, MAX_IDENTIFIER_BYTES)
            || value.signed_time_millis == 0
            || value.authority_jws_sha256.iter().all(|byte| *byte == 0)
        {
            return Err(StoreValidationError::Identifier);
        }
        Ok(Self {
            application: value.application,
            notification_request_id: std::mem::take(&mut value.notification_request_id),
            notification_type: std::mem::take(&mut value.notification_type),
            notification_subtype: value.notification_subtype.take(),
            purchase_order_id: std::mem::take(&mut value.purchase_order_id),
            purchase_token: std::mem::take(&mut value.purchase_token),
            signed_time_millis: value.signed_time_millis,
            authority_jws_sha256: value.authority_jws_sha256,
        })
    }

    pub fn application(&self) -> AppGalleryApplication {
        self.application
    }

    pub fn notification_request_id(&self) -> &str {
        &self.notification_request_id
    }

    pub fn notification_type(&self) -> &str {
        &self.notification_type
    }

    pub fn notification_subtype(&self) -> Option<&str> {
        self.notification_subtype.as_deref()
    }

    pub fn purchase_order_id(&self) -> &str {
        &self.purchase_order_id
    }

    pub fn purchase_token(&self) -> &str {
        &self.purchase_token
    }

    pub fn signed_time_millis(&self) -> u64 {
        self.signed_time_millis
    }

    pub fn authority_jws_sha256(&self) -> &[u8; 32] {
        &self.authority_jws_sha256
    }
}

impl Drop for AppGalleryOrderRefreshTrigger {
    fn drop(&mut self) {
        self.notification_request_id.zeroize();
        self.notification_type.zeroize();
        if let Some(value) = self.notification_subtype.as_mut() {
            value.zeroize();
        }
        self.purchase_order_id.zeroize();
        self.purchase_token.zeroize();
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct NotificationPayload {
    notification_type: String,
    #[serde(default)]
    notification_subtype: Option<String>,
    notification_request_id: String,
    notification_meta_data: NotificationMetaData,
    notification_version: String,
    signed_time: u64,
}

impl Drop for NotificationPayload {
    fn drop(&mut self) {
        self.notification_type.zeroize();
        if let Some(value) = self.notification_subtype.as_mut() {
            value.zeroize();
        }
        self.notification_request_id.zeroize();
        self.notification_version.zeroize();
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct NotificationMetaData {
    environment: String,
    application_id: String,
    package_name: String,
    #[serde(rename = "type")]
    product_type: u8,
    purchase_token: String,
    #[serde(default)]
    purchase_order_id: String,
}

impl Drop for NotificationMetaData {
    fn drop(&mut self) {
        self.environment.zeroize();
        self.application_id.zeroize();
        self.package_name.zeroize();
        self.purchase_token.zeroize();
        self.purchase_order_id.zeroize();
    }
}

fn valid_identifier(value: &str, maximum: usize) -> bool {
    !value.is_empty()
        && value.len() <= maximum
        && value.chars().all(|character| !character.is_control())
}
