use super::{
    canonical_uuid, event, valid_identifier, EventInput, StoreEnvironment, StoreProductKind,
    StoreValidationError, VerifiedProductCatalog,
};
use crate::api::AuthenticatedAccount;
use crate::domain::{EventDisposition, Storefront, VerifiedStoreEvent};
use zeroize::Zeroize;

#[derive(Clone, Eq, PartialEq)]
pub struct MicrosoftCollectionReference {
    pub store_id_key: String,
    pub local_ticket_reference: String,
    pub expected_offer_token: String,
}

impl Drop for MicrosoftCollectionReference {
    fn drop(&mut self) {
        self.store_id_key.zeroize();
        self.local_ticket_reference.zeroize();
        self.expected_offer_token.zeroize();
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum MicrosoftOwnership {
    OwnedByBeneficiary,
    Other,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum MicrosoftStatus {
    Active,
    Expired,
    Revoked,
    Banned,
}

#[derive(Clone, Eq, PartialEq)]
pub struct MicrosoftCollectionClaims {
    pub environment: StoreEnvironment,
    pub local_ticket_reference: String,
    pub in_app_offer_token: String,
    pub product_id: String,
    pub sku_id: String,
    pub transaction_id: String,
    pub product_kind: StoreProductKind,
    pub ownership: MicrosoftOwnership,
    pub sku_type: String,
    pub status: MicrosoftStatus,
    pub start_at_unix_millis: u64,
    pub end_at_unix_millis: u64,
    pub queried_at_unix_millis: u64,
    pub modified_at_unix_millis: u64,
    pub authority_response_sha256: [u8; 32],
}

impl Drop for MicrosoftCollectionClaims {
    fn drop(&mut self) {
        self.local_ticket_reference.zeroize();
        self.in_app_offer_token.zeroize();
        self.product_id.zeroize();
        self.sku_id.zeroize();
        self.transaction_id.zeroize();
        self.sku_type.zeroize();
    }
}

/// Production implementations authenticate to the Collections API, bind the Store ID key and
/// return one exact collection item. The Store ID key is never retained by this module.
pub trait MicrosoftCollectionsVerifier {
    fn query_durable(
        &self,
        reference: &MicrosoftCollectionReference,
    ) -> Result<MicrosoftCollectionClaims, StoreValidationError>;
}

pub fn admit_microsoft_store(
    verifier: &impl MicrosoftCollectionsVerifier,
    catalog: &VerifiedProductCatalog,
    principal: &AuthenticatedAccount,
    reference: &MicrosoftCollectionReference,
) -> Result<VerifiedStoreEvent, StoreValidationError> {
    if !valid_identifier(&reference.store_id_key, 16 * 1024)
        || !valid_identifier(&reference.local_ticket_reference, 256)
        || !valid_identifier(&reference.expected_offer_token, 256)
    {
        return Err(StoreValidationError::Identifier);
    }
    let claims = verifier.query_durable(reference)?;
    if claims.environment != StoreEnvironment::Production {
        return Err(StoreValidationError::Environment);
    }
    if claims.local_ticket_reference != reference.local_ticket_reference {
        return Err(StoreValidationError::AccountBinding);
    }
    if claims.in_app_offer_token != reference.expected_offer_token {
        return Err(StoreValidationError::Product);
    }
    if claims.product_kind != StoreProductKind::Durable
        || claims.ownership != MicrosoftOwnership::OwnedByBeneficiary
        || claims.sku_type != "Full"
        || !valid_identifier(&claims.product_id, 256)
        || !valid_identifier(&claims.sku_id, 128)
        || !canonical_uuid(&claims.transaction_id)
    {
        return Err(StoreValidationError::ProductKind);
    }
    if claims.status == MicrosoftStatus::Active
        && (claims.start_at_unix_millis == 0
            || claims.start_at_unix_millis > claims.queried_at_unix_millis
            || claims.queried_at_unix_millis >= claims.end_at_unix_millis)
    {
        return Err(StoreValidationError::Time);
    }
    let observed_at = claims
        .modified_at_unix_millis
        .checked_div(1000)
        .filter(|value| *value > 0)
        .ok_or(StoreValidationError::Time)?;
    event(
        catalog,
        EventInput {
            storefront: Storefront::MicrosoftStore,
            transaction_id: &claims.transaction_id,
            account: principal.subject(),
            product_id: &claims.in_app_offer_token,
            kind: claims.product_kind,
            currency: None,
            price_minor: None,
            disposition: match claims.status {
                MicrosoftStatus::Active => EventDisposition::Active,
                MicrosoftStatus::Expired | MicrosoftStatus::Revoked | MicrosoftStatus::Banned => {
                    EventDisposition::Revoked
                }
            },
            store_sequence: claims.modified_at_unix_millis,
            observed_at_unix_seconds: observed_at,
            authority_receipt_sha256: claims.authority_response_sha256,
        },
    )
}
