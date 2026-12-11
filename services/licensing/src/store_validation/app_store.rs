use super::{
    canonical_uuid, event, valid_identifier, EventInput, StoreEnvironment, StoreProductKind,
    StoreValidationError, VerifiedProductCatalog,
};
use crate::api::AuthenticatedAccount;
use crate::domain::{EventDisposition, Storefront, VerifiedStoreEvent};
use zeroize::Zeroize;

const BUNDLE_ID: &str = "com.superconnect.ipad";

#[derive(Clone, Eq, PartialEq)]
pub struct AppStoreTransactionReference {
    pub transaction_id: String,
    pub expected_app_account_token: String,
}

impl Drop for AppStoreTransactionReference {
    fn drop(&mut self) {
        self.transaction_id.zeroize();
        self.expected_app_account_token.zeroize();
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AppStoreOwnership {
    Purchased,
    FamilyShared,
}

#[derive(Clone, Eq, PartialEq)]
pub struct AppStoreTransactionClaims {
    pub environment: StoreEnvironment,
    pub bundle_id: String,
    pub transaction_id: String,
    pub app_account_token: Option<String>,
    pub product_id: String,
    pub product_kind: StoreProductKind,
    pub ownership: AppStoreOwnership,
    pub quantity: u32,
    pub currency: String,
    /// Apple's signed transaction price is the configured price multiplied by 1000.
    pub price_milliunits: u64,
    pub signed_date_millis: u64,
    pub revocation_date_millis: Option<u64>,
    pub authority_jws_sha256: [u8; 32],
}

impl Drop for AppStoreTransactionClaims {
    fn drop(&mut self) {
        self.bundle_id.zeroize();
        self.transaction_id.zeroize();
        self.app_account_token.zeroize();
        self.product_id.zeroize();
        self.currency.zeroize();
    }
}

/// Trust-injection boundary. Production implementations must verify Apple's JWS certificate chain,
/// signature, bundle and environment before returning claims.
pub trait AppStoreJwsVerifier {
    fn verify_transaction(
        &self,
        reference: &AppStoreTransactionReference,
    ) -> Result<AppStoreTransactionClaims, StoreValidationError>;
}

pub fn admit_app_store(
    verifier: &impl AppStoreJwsVerifier,
    catalog: &VerifiedProductCatalog,
    principal: &AuthenticatedAccount,
    reference: &AppStoreTransactionReference,
) -> Result<VerifiedStoreEvent, StoreValidationError> {
    if !valid_identifier(&reference.transaction_id, 256)
        || !canonical_uuid(&reference.expected_app_account_token)
    {
        return Err(StoreValidationError::Identifier);
    }
    let claims = verifier.verify_transaction(reference)?;
    if claims.environment != StoreEnvironment::Production {
        return Err(StoreValidationError::Environment);
    }
    if claims.bundle_id != BUNDLE_ID || claims.transaction_id != reference.transaction_id {
        return Err(StoreValidationError::Application);
    }
    if claims.app_account_token.as_deref() != Some(&reference.expected_app_account_token) {
        return Err(StoreValidationError::AccountBinding);
    }
    if claims.product_kind != StoreProductKind::NonConsumable
        || claims.ownership != AppStoreOwnership::Purchased
        || claims.quantity != 1
    {
        return Err(StoreValidationError::ProductKind);
    }
    if claims.price_milliunits % 10 != 0 {
        return Err(StoreValidationError::Price);
    }
    if claims
        .revocation_date_millis
        .is_some_and(|value| value == 0 || value > claims.signed_date_millis)
    {
        return Err(StoreValidationError::Time);
    }
    let price_minor =
        u32::try_from(claims.price_milliunits / 10).map_err(|_| StoreValidationError::Price)?;
    let observed_at = claims
        .signed_date_millis
        .checked_div(1000)
        .filter(|value| *value > 0)
        .ok_or(StoreValidationError::Time)?;
    event(
        catalog,
        EventInput {
            storefront: Storefront::AppStore,
            transaction_id: &claims.transaction_id,
            account: principal.subject(),
            product_id: &claims.product_id,
            kind: claims.product_kind,
            currency: Some(&claims.currency),
            price_minor: Some(price_minor),
            disposition: if claims.revocation_date_millis.is_some() {
                EventDisposition::Revoked
            } else {
                EventDisposition::Active
            },
            store_sequence: claims.signed_date_millis,
            observed_at_unix_seconds: observed_at,
            authority_receipt_sha256: claims.authority_jws_sha256,
        },
    )
}
