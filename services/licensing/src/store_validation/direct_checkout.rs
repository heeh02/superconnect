use super::{
    event, valid_identifier, EventInput, StoreEnvironment, StoreProductKind, StoreValidationError,
    VerifiedProductCatalog,
};
use crate::api::AuthenticatedAccount;
use crate::domain::{AccountSubject, EventDisposition, Storefront, VerifiedStoreEvent};
use std::sync::Arc;
use zeroize::Zeroize;

#[derive(Clone, Eq, PartialEq)]
pub struct ApprovedCheckoutReference {
    pub checkout_session_id: String,
    pub expected_account_binding: String,
}

impl Drop for ApprovedCheckoutReference {
    fn drop(&mut self) {
        self.checkout_session_id.zeroize();
        self.expected_account_binding.zeroize();
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ApprovedCheckoutState {
    Paid,
    Refunded,
    Revoked,
}

#[derive(Clone, Eq, PartialEq)]
pub struct ApprovedCheckoutClaims {
    pub checkout_session_id: String,
    pub transaction_id: String,
    pub account_binding: String,
    pub product_id: String,
    pub product_kind: StoreProductKind,
    pub environment: StoreEnvironment,
    pub currency: String,
    pub price_minor: u32,
    pub state: ApprovedCheckoutState,
    pub authority_sequence: u64,
    pub observed_at_unix_seconds: u64,
    /// Stable v1 digest of the verified entitlement facts used for ledger idempotency.
    pub authority_receipt_sha256: [u8; 32],
    /// Exact provider response bytes for external evidence and diagnostics only.
    pub authority_response_sha256: [u8; 32],
}

impl Drop for ApprovedCheckoutClaims {
    fn drop(&mut self) {
        self.checkout_session_id.zeroize();
        self.transaction_id.zeroize();
        self.account_binding.zeroize();
        self.product_id.zeroize();
        self.currency.zeroize();
    }
}

/// Production implementations verify one server-to-server checkout response and account binding.
/// Browser return parameters and client callbacks are not sufficient.
pub trait ApprovedCheckoutVerifier {
    fn verify_checkout(
        &self,
        reference: &ApprovedCheckoutReference,
    ) -> Result<ApprovedCheckoutClaims, StoreValidationError>;
}

impl<T: ApprovedCheckoutVerifier + ?Sized> ApprovedCheckoutVerifier for Arc<T> {
    fn verify_checkout(
        &self,
        reference: &ApprovedCheckoutReference,
    ) -> Result<ApprovedCheckoutClaims, StoreValidationError> {
        (**self).verify_checkout(reference)
    }
}

pub fn admit_approved_direct_checkout(
    verifier: &impl ApprovedCheckoutVerifier,
    catalog: &VerifiedProductCatalog,
    principal: &AuthenticatedAccount,
    reference: &ApprovedCheckoutReference,
) -> Result<VerifiedStoreEvent, StoreValidationError> {
    if !valid_identifier(&reference.checkout_session_id, 256)
        || !valid_identifier(&reference.expected_account_binding, 256)
    {
        return Err(StoreValidationError::Identifier);
    }
    let claims = verifier.verify_checkout(reference)?;
    if claims.checkout_session_id != reference.checkout_session_id {
        return Err(StoreValidationError::Authority);
    }
    if claims.account_binding != reference.expected_account_binding {
        return Err(StoreValidationError::AccountBinding);
    }
    admit_approved_direct_checkout_claims(catalog, principal.subject(), claims)
}

pub(crate) fn admit_approved_direct_checkout_claims(
    catalog: &VerifiedProductCatalog,
    account: &AccountSubject,
    claims: ApprovedCheckoutClaims,
) -> Result<VerifiedStoreEvent, StoreValidationError> {
    if claims.environment != StoreEnvironment::Production {
        return Err(StoreValidationError::Environment);
    }
    if claims.product_kind != StoreProductKind::NonConsumable {
        return Err(StoreValidationError::ProductKind);
    }
    event(
        catalog,
        EventInput {
            storefront: Storefront::ApprovedDirectCheckout,
            transaction_id: &claims.transaction_id,
            account,
            product_id: &claims.product_id,
            kind: claims.product_kind,
            currency: Some(&claims.currency),
            price_minor: Some(claims.price_minor),
            disposition: match claims.state {
                ApprovedCheckoutState::Paid => EventDisposition::Active,
                ApprovedCheckoutState::Refunded | ApprovedCheckoutState::Revoked => {
                    EventDisposition::Revoked
                }
            },
            store_sequence: claims.authority_sequence,
            observed_at_unix_seconds: claims.observed_at_unix_seconds,
            authority_receipt_sha256: claims.authority_receipt_sha256,
        },
    )
}
