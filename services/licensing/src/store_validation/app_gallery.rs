use super::{
    event, valid_identifier, EventInput, StoreEnvironment, StoreProductKind, StoreValidationError,
    VerifiedProductCatalog,
};
use crate::api::AuthenticatedAccount;
use crate::domain::{EventDisposition, Storefront, VerifiedStoreEvent};
use zeroize::Zeroize;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AppGalleryApplication {
    Android,
    HarmonyOs,
}

#[derive(Clone, Eq, PartialEq)]
pub struct AppGalleryOrderReference {
    pub application: AppGalleryApplication,
    pub purchase_order_id: String,
    pub purchase_token: String,
    pub product_id: String,
    pub expected_account_binding: String,
}

#[derive(Clone, Copy)]
pub struct AppGalleryOrderQuery<'a> {
    pub application: AppGalleryApplication,
    pub purchase_order_id: &'a str,
    pub purchase_token: &'a str,
}

impl AppGalleryOrderReference {
    pub fn query(&self) -> AppGalleryOrderQuery<'_> {
        AppGalleryOrderQuery {
            application: self.application,
            purchase_order_id: &self.purchase_order_id,
            purchase_token: &self.purchase_token,
        }
    }
}

impl Drop for AppGalleryOrderReference {
    fn drop(&mut self) {
        self.purchase_order_id.zeroize();
        self.purchase_token.zeroize();
        self.product_id.zeroize();
        self.expected_account_binding.zeroize();
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AppGalleryPurchaseState {
    Purchased,
    Refunded,
    Cancelled,
}

#[derive(Clone, Eq, PartialEq)]
pub struct AppGalleryOrderClaims {
    pub environment: StoreEnvironment,
    pub application: AppGalleryApplication,
    pub purchase_token: String,
    pub purchase_order_id: String,
    pub product_id: String,
    pub product_kind: StoreProductKind,
    pub account_binding: String,
    pub currency: String,
    pub price_minor: u32,
    pub state: AppGalleryPurchaseState,
    pub authority_sequence: u64,
    pub observed_at_unix_seconds: u64,
    pub authority_response_sha256: [u8; 32],
}

impl Drop for AppGalleryOrderClaims {
    fn drop(&mut self) {
        self.purchase_token.zeroize();
        self.purchase_order_id.zeroize();
        self.product_id.zeroize();
        self.account_binding.zeroize();
        self.currency.zeroize();
    }
}

/// Production implementations query the AppGallery order service and verify the returned purchase
/// signature before returning claims. Client `InAppPurchaseData` alone is insufficient.
pub trait AppGalleryOrderVerifier {
    fn verify_order(
        &self,
        query: &AppGalleryOrderQuery<'_>,
    ) -> Result<AppGalleryOrderClaims, StoreValidationError>;
}

pub fn admit_app_gallery(
    verifier: &impl AppGalleryOrderVerifier,
    catalog: &VerifiedProductCatalog,
    principal: &AuthenticatedAccount,
    reference: &AppGalleryOrderReference,
) -> Result<VerifiedStoreEvent, StoreValidationError> {
    validate_reference(reference)?;
    let claims = verifier.verify_order(&reference.query())?;
    admit_app_gallery_claims(claims, catalog, principal, reference)
}

pub(crate) fn admit_app_gallery_claims(
    claims: AppGalleryOrderClaims,
    catalog: &VerifiedProductCatalog,
    principal: &AuthenticatedAccount,
    reference: &AppGalleryOrderReference,
) -> Result<VerifiedStoreEvent, StoreValidationError> {
    validate_reference(reference)?;
    if claims.environment != StoreEnvironment::Production {
        return Err(StoreValidationError::Environment);
    }
    if claims.application != reference.application
        || claims.purchase_token != reference.purchase_token
        || claims.purchase_order_id != reference.purchase_order_id
        || claims.product_id != reference.product_id
    {
        return Err(StoreValidationError::Application);
    }
    if claims.account_binding != reference.expected_account_binding {
        return Err(StoreValidationError::AccountBinding);
    }
    if claims.product_kind != StoreProductKind::NonConsumable {
        return Err(StoreValidationError::ProductKind);
    }
    event(
        catalog,
        EventInput {
            storefront: Storefront::AppGallery,
            transaction_id: &claims.purchase_order_id,
            account: principal.subject(),
            product_id: &claims.product_id,
            kind: claims.product_kind,
            currency: Some(&claims.currency),
            price_minor: Some(claims.price_minor),
            disposition: match claims.state {
                AppGalleryPurchaseState::Purchased => EventDisposition::Active,
                AppGalleryPurchaseState::Refunded | AppGalleryPurchaseState::Cancelled => {
                    EventDisposition::Revoked
                }
            },
            store_sequence: claims.authority_sequence,
            observed_at_unix_seconds: claims.observed_at_unix_seconds,
            authority_receipt_sha256: claims.authority_response_sha256,
        },
    )
}

fn validate_reference(reference: &AppGalleryOrderReference) -> Result<(), StoreValidationError> {
    if !valid_identifier(&reference.purchase_order_id, 256)
        || !valid_identifier(&reference.purchase_token, 256)
        || !valid_identifier(&reference.product_id, 256)
        || !valid_identifier(&reference.expected_account_binding, 256)
    {
        return Err(StoreValidationError::Identifier);
    }
    Ok(())
}
