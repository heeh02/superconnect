//! Paddle transaction verification for the approved direct-checkout channel.
//!
//! This module deliberately owns one provider transport and one provider response mapping. The
//! checkout browser never enters this boundary: the server queries Paddle with a server-only API
//! key, derives the email account subject through the shared activation key and returns only typed
//! claims to the existing Store admission layer.

use crate::email_activation::EmailActivationKey;
use crate::store_validation::{
    ApprovedCheckoutClaims, ApprovedCheckoutReference, ApprovedCheckoutState,
    ApprovedCheckoutVerifier, StoreEnvironment, StoreProductKind, StoreValidationError,
};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::sync::Arc;
use time::{format_description::well_known::Rfc3339, OffsetDateTime};
use zeroize::{Zeroize, Zeroizing};

const MAX_PRICE_ID_BYTES: usize = 64;
const MAX_TRANSACTION_ID_BYTES: usize = 64;
const SUPPORTER_PRODUCT_ID: &str = "com.superconnect.commercial.supporter6.v1";
const ALL_DEVICE_PRODUCT_ID: &str = "com.superconnect.commercial.all-device66.v1";

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PaddleConfigurationError {
    InvalidCredential,
    InvalidPriceId,
    HttpClient,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PaddleTransactionTransportError {
    Unavailable,
    Rejected,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PaddleApiEnvironment {
    Live,
    Sandbox,
}

pub trait PaddleTransactionTransport: Send + Sync + 'static {
    fn environment(&self) -> PaddleApiEnvironment;

    fn get_transaction(
        &self,
        transaction_id: &str,
    ) -> Result<Zeroizing<Vec<u8>>, PaddleTransactionTransportError>;
}

pub struct PaddleTransactionVerifier<T> {
    transport: T,
    email_key: Arc<EmailActivationKey>,
    supporter_price_id: String,
    all_device_price_id: String,
}

impl<T> PaddleTransactionVerifier<T> {
    pub fn new(
        transport: T,
        email_key: Arc<EmailActivationKey>,
        supporter_price_id: String,
        all_device_price_id: String,
    ) -> Result<Self, PaddleConfigurationError> {
        if !valid_paddle_id(&supporter_price_id, "pri_", MAX_PRICE_ID_BYTES)
            || !valid_paddle_id(&all_device_price_id, "pri_", MAX_PRICE_ID_BYTES)
            || supporter_price_id == all_device_price_id
        {
            return Err(PaddleConfigurationError::InvalidPriceId);
        }
        Ok(Self {
            transport,
            email_key,
            supporter_price_id,
            all_device_price_id,
        })
    }
}

impl<T: PaddleTransactionTransport> PaddleTransactionVerifier<T> {
    /// Query current provider state without trusting notification payload entitlement fields.
    pub fn verify_transaction(
        &self,
        transaction_id: &str,
    ) -> Result<ApprovedCheckoutClaims, StoreValidationError> {
        self.verify_transaction_for_notification(transaction_id, None, 0)
    }

    pub fn verify_transaction_for_notification(
        &self,
        transaction_id: &str,
        expected_adjustment_id: Option<&str>,
        minimum_provider_sequence: u64,
    ) -> Result<ApprovedCheckoutClaims, StoreValidationError> {
        if !valid_paddle_id(transaction_id, "txn_", MAX_TRANSACTION_ID_BYTES) {
            return Err(StoreValidationError::Identifier);
        }
        let response = self
            .transport
            .get_transaction(transaction_id)
            .map_err(map_transport_error)?;
        let authority_response_sha256: [u8; 32] = Sha256::digest(response.as_slice()).into();
        let mut envelope: PaddleTransactionResponse =
            serde_json::from_slice(response.as_slice())
                .map_err(|_| StoreValidationError::Authority)?;
        let transaction = &mut envelope.data;

        if transaction.id != transaction_id {
            return Err(StoreValidationError::Authority);
        }
        if transaction.status != "completed" || transaction.collection_mode != "automatic" {
            return Err(StoreValidationError::State);
        }
        if transaction.subscription_id.is_some() {
            return Err(StoreValidationError::ProductKind);
        }
        if transaction.items.len() != 1 {
            return Err(StoreValidationError::ProductKind);
        }
        let item = &transaction.items[0];
        if item.quantity != 1 || !item.price.billing_cycle.is_null() {
            return Err(StoreValidationError::ProductKind);
        }

        let (product_id, price_minor) = if item.price.id == self.supporter_price_id {
            (SUPPORTER_PRODUCT_ID, 600)
        } else if item.price.id == self.all_device_price_id {
            (ALL_DEVICE_PRODUCT_ID, 6600)
        } else {
            return Err(StoreValidationError::Product);
        };
        if transaction.currency_code != "CNY"
            || transaction.details.totals.currency_code != transaction.currency_code
        {
            return Err(StoreValidationError::Currency);
        }
        if transaction.details.totals.grand_total != price_minor.to_string() {
            return Err(StoreValidationError::Price);
        }

        let customer = transaction
            .customer
            .as_ref()
            .ok_or(StoreValidationError::AccountBinding)?;
        let account = self
            .email_key
            .account_subject_for_email(&customer.email)
            .map_err(|_| StoreValidationError::AccountBinding)?;
        let transaction_time = parse_provider_time(&transaction.updated_at)?;
        require_notification_version(
            transaction,
            transaction_time,
            expected_adjustment_id,
            minimum_provider_sequence,
        )?;
        let (state, authority_time) = adjustment_state(transaction, transaction_time)?;
        let environment = match self.transport.environment() {
            PaddleApiEnvironment::Live => StoreEnvironment::Production,
            PaddleApiEnvironment::Sandbox => StoreEnvironment::Sandbox,
        };
        let authority_receipt_sha256 = stable_authority_digest(
            transaction_id,
            account.as_str(),
            product_id,
            price_minor,
            state,
            authority_time,
            environment,
        );
        Ok(ApprovedCheckoutClaims {
            checkout_session_id: transaction.id.clone(),
            transaction_id: transaction.id.clone(),
            account_binding: account.as_str().to_owned(),
            product_id: product_id.to_owned(),
            product_kind: StoreProductKind::NonConsumable,
            environment,
            currency: "CNY".to_owned(),
            price_minor,
            state,
            authority_sequence: authority_time.sequence,
            observed_at_unix_seconds: authority_time.seconds,
            authority_receipt_sha256,
            authority_response_sha256,
        })
    }
}

impl<T: PaddleTransactionTransport> ApprovedCheckoutVerifier for PaddleTransactionVerifier<T> {
    fn verify_checkout(
        &self,
        reference: &ApprovedCheckoutReference,
    ) -> Result<ApprovedCheckoutClaims, StoreValidationError> {
        let claims = self.verify_transaction(&reference.checkout_session_id)?;
        if claims.account_binding != reference.expected_account_binding {
            return Err(StoreValidationError::AccountBinding);
        }
        Ok(claims)
    }
}

#[derive(Deserialize)]
struct PaddleTransactionResponse {
    data: PaddleTransaction,
}

#[derive(Deserialize)]
struct PaddleTransaction {
    id: String,
    status: String,
    currency_code: String,
    collection_mode: String,
    subscription_id: Option<String>,
    updated_at: String,
    customer: Option<PaddleCustomer>,
    items: Vec<PaddleItem>,
    details: PaddleDetails,
    #[serde(default)]
    adjustments: Vec<PaddleAdjustment>,
}

impl Drop for PaddleTransaction {
    fn drop(&mut self) {
        self.id.zeroize();
        self.status.zeroize();
        self.currency_code.zeroize();
        self.collection_mode.zeroize();
        if let Some(value) = self.subscription_id.as_mut() {
            value.zeroize();
        }
        self.updated_at.zeroize();
    }
}

#[derive(Deserialize)]
struct PaddleCustomer {
    email: String,
}

impl Drop for PaddleCustomer {
    fn drop(&mut self) {
        self.email.zeroize();
    }
}

#[derive(Deserialize)]
struct PaddleItem {
    quantity: u32,
    price: PaddlePrice,
}

#[derive(Deserialize)]
struct PaddlePrice {
    id: String,
    billing_cycle: serde_json::Value,
}

impl Drop for PaddlePrice {
    fn drop(&mut self) {
        self.id.zeroize();
    }
}

#[derive(Deserialize)]
struct PaddleDetails {
    totals: PaddleTotals,
}

#[derive(Deserialize)]
struct PaddleTotals {
    grand_total: String,
    currency_code: String,
}

impl Drop for PaddleTotals {
    fn drop(&mut self) {
        self.grand_total.zeroize();
        self.currency_code.zeroize();
    }
}

#[derive(Deserialize)]
struct PaddleAdjustment {
    id: Option<String>,
    action: String,
    status: String,
    updated_at: String,
}

impl Drop for PaddleAdjustment {
    fn drop(&mut self) {
        if let Some(value) = self.id.as_mut() {
            value.zeroize();
        }
        self.action.zeroize();
        self.status.zeroize();
        self.updated_at.zeroize();
    }
}

#[derive(Clone, Copy, Debug, Eq, Ord, PartialEq, PartialOrd)]
struct ProviderTime {
    seconds: u64,
    sequence: u64,
}

fn require_notification_version(
    transaction: &PaddleTransaction,
    transaction_time: ProviderTime,
    expected_adjustment_id: Option<&str>,
    minimum_provider_sequence: u64,
) -> Result<(), StoreValidationError> {
    if minimum_provider_sequence == 0 {
        return Ok(());
    }
    let observed = match expected_adjustment_id {
        None => transaction_time.sequence >= minimum_provider_sequence,
        Some(expected) => transaction.adjustments.iter().any(|adjustment| {
            adjustment.id.as_deref() == Some(expected)
                && parse_provider_time(&adjustment.updated_at)
                    .is_ok_and(|value| value.sequence >= minimum_provider_sequence)
        }),
    };
    observed.then_some(()).ok_or(StoreValidationError::State)
}

fn stable_authority_digest(
    transaction_id: &str,
    account_binding: &str,
    product_id: &str,
    price_minor: u32,
    state: ApprovedCheckoutState,
    authority_time: ProviderTime,
    environment: StoreEnvironment,
) -> [u8; 32] {
    let mut digest = Sha256::new();
    digest.update(b"SC-PADDLE-AUTHORITY-v1\0");
    for value in [transaction_id, account_binding, product_id, "CNY"] {
        digest.update((value.len() as u64).to_be_bytes());
        digest.update(value.as_bytes());
    }
    digest.update(price_minor.to_be_bytes());
    digest.update([match state {
        ApprovedCheckoutState::Paid => 0,
        ApprovedCheckoutState::Refunded => 1,
        ApprovedCheckoutState::Revoked => 2,
    }]);
    digest.update(authority_time.sequence.to_be_bytes());
    digest.update([match environment {
        StoreEnvironment::Production => 0,
        StoreEnvironment::Sandbox => 1,
    }]);
    digest.finalize().into()
}

fn adjustment_state(
    transaction: &PaddleTransaction,
    transaction_time: ProviderTime,
) -> Result<(ApprovedCheckoutState, ProviderTime), StoreValidationError> {
    let mut authority_time = transaction_time;
    let mut latest_state = ApprovedCheckoutState::Paid;
    let mut latest_state_time = ProviderTime {
        seconds: 0,
        sequence: 0,
    };
    let mut latest_state_rank = 0_u8;
    let mut approved_refund = false;
    for adjustment in &transaction.adjustments {
        let adjustment_time = parse_provider_time(&adjustment.updated_at)?;
        authority_time = authority_time.max(adjustment_time);
        if adjustment.status != "approved" {
            continue;
        }
        let (state, rank) = match adjustment.action.as_str() {
            "refund" => {
                approved_refund = true;
                (ApprovedCheckoutState::Refunded, 1)
            }
            "chargeback" | "chargeback_warning" => (ApprovedCheckoutState::Revoked, 2),
            "chargeback_reverse" | "chargeback_warning_reverse" => (ApprovedCheckoutState::Paid, 3),
            _ => continue,
        };
        if adjustment_time > latest_state_time
            || (adjustment_time == latest_state_time && rank > latest_state_rank)
        {
            latest_state = state;
            latest_state_time = adjustment_time;
            latest_state_rank = rank;
        }
    }
    if approved_refund {
        latest_state = ApprovedCheckoutState::Refunded;
    }
    Ok((latest_state, authority_time))
}

pub(super) fn valid_paddle_id(value: &str, prefix: &str, maximum: usize) -> bool {
    let bytes = value.as_bytes();
    bytes.len() == prefix.len() + 26
        && bytes.len() <= maximum
        && bytes.starts_with(prefix.as_bytes())
        && bytes[prefix.len()..]
            .iter()
            .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit())
}

fn map_transport_error(error: PaddleTransactionTransportError) -> StoreValidationError {
    match error {
        PaddleTransactionTransportError::Unavailable => StoreValidationError::Unavailable,
        PaddleTransactionTransportError::Rejected => StoreValidationError::Authority,
    }
}

fn parse_provider_time(value: &str) -> Result<ProviderTime, StoreValidationError> {
    let parsed = OffsetDateTime::parse(value, &Rfc3339).map_err(|_| StoreValidationError::Time)?;
    let seconds = u64::try_from(parsed.unix_timestamp()).map_err(|_| StoreValidationError::Time)?;
    if seconds == 0 {
        return Err(StoreValidationError::Time);
    }
    let sequence = seconds
        .checked_mul(1_000_000_000)
        .and_then(|value| value.checked_add(u64::from(parsed.nanosecond())))
        .ok_or(StoreValidationError::Time)?;
    Ok(ProviderTime { seconds, sequence })
}
