//! Store-server admission boundary for one-time Superconnect grants.
//!
//! Provider gateways own network authentication and signature verification. This module accepts
//! only their typed results, joins them to an independently verified price catalog, and emits the
//! domain event. Client receipts and SDK callbacks never reach the ledger directly.

use crate::domain::{
    AccountSubject, EventDisposition, Offer, PurchaseSemantics, Storefront, TransactionId,
    VerifiedStoreEvent,
};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;

mod app_gallery;
mod app_store;
mod direct_checkout;
mod microsoft_store;

pub(crate) use app_gallery::admit_app_gallery_claims;
pub use app_gallery::{
    admit_app_gallery, AppGalleryApplication, AppGalleryOrderClaims, AppGalleryOrderQuery,
    AppGalleryOrderReference, AppGalleryOrderVerifier, AppGalleryPurchaseState,
};
pub use app_store::{
    admit_app_store, AppStoreJwsVerifier, AppStoreOwnership, AppStoreTransactionClaims,
    AppStoreTransactionReference,
};
pub(crate) use direct_checkout::admit_approved_direct_checkout_claims;
pub use direct_checkout::{
    admit_approved_direct_checkout, ApprovedCheckoutClaims, ApprovedCheckoutReference,
    ApprovedCheckoutState, ApprovedCheckoutVerifier,
};
pub use microsoft_store::{
    admit_microsoft_store, MicrosoftCollectionClaims, MicrosoftCollectionReference,
    MicrosoftCollectionsVerifier, MicrosoftOwnership, MicrosoftStatus,
};

const MAX_PRODUCT_ID_BYTES: usize = 256;

#[derive(Clone, Copy, Debug, Eq, Ord, PartialEq, PartialOrd)]
pub enum StoreProductKind {
    NonConsumable,
    Durable,
    Consumable,
    Subscription,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum StoreEnvironment {
    Production,
    Sandbox,
}

#[derive(Clone, Debug, Eq, Ord, PartialEq, PartialOrd)]
struct CatalogKey {
    storefront: Storefront,
    product_id: String,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct VerifiedCatalogEntry {
    pub storefront: Storefront,
    pub product_id: String,
    pub offer: Offer,
    pub kind: StoreProductKind,
    pub currency: String,
    pub price_minor: u32,
    pub price_observation_sha256: [u8; 32],
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct VerifiedProductCatalog {
    entries: BTreeMap<CatalogKey, VerifiedCatalogEntry>,
}

impl VerifiedProductCatalog {
    pub fn new(
        entries: impl IntoIterator<Item = VerifiedCatalogEntry>,
    ) -> Result<Self, StoreValidationError> {
        let mut result = BTreeMap::new();
        for entry in entries {
            if !valid_identifier(&entry.product_id, MAX_PRODUCT_ID_BYTES)
                || entry.currency != "CNY"
                || entry.price_minor != entry.offer.expected_price_minor()
                || all_zero(&entry.price_observation_sha256)
                || !matches!(
                    (entry.storefront, entry.kind),
                    (
                        Storefront::AppStore | Storefront::AppGallery,
                        StoreProductKind::NonConsumable
                    ) | (
                        Storefront::ApprovedDirectCheckout,
                        StoreProductKind::NonConsumable
                    ) | (Storefront::MicrosoftStore, StoreProductKind::Durable)
                )
            {
                return Err(StoreValidationError::Catalog);
            }
            let key = CatalogKey {
                storefront: entry.storefront,
                product_id: entry.product_id.clone(),
            };
            if result.insert(key, entry).is_some() {
                return Err(StoreValidationError::Catalog);
            }
        }
        if result.is_empty() {
            return Err(StoreValidationError::Catalog);
        }
        Ok(Self { entries: result })
    }

    fn entry(
        &self,
        storefront: Storefront,
        product_id: &str,
    ) -> Result<&VerifiedCatalogEntry, StoreValidationError> {
        self.entries
            .get(&CatalogKey {
                storefront,
                product_id: product_id.to_owned(),
            })
            .ok_or(StoreValidationError::Product)
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum StoreValidationError {
    Authority,
    AccountBinding,
    Application,
    Catalog,
    Currency,
    Environment,
    Identifier,
    Price,
    Product,
    ProductKind,
    State,
    Time,
    Unavailable,
}

struct EventInput<'a> {
    storefront: Storefront,
    transaction_id: &'a str,
    account: &'a AccountSubject,
    product_id: &'a str,
    kind: StoreProductKind,
    currency: Option<&'a str>,
    price_minor: Option<u32>,
    disposition: EventDisposition,
    store_sequence: u64,
    observed_at_unix_seconds: u64,
    authority_receipt_sha256: [u8; 32],
}

fn event(
    catalog: &VerifiedProductCatalog,
    input: EventInput<'_>,
) -> Result<VerifiedStoreEvent, StoreValidationError> {
    let entry = catalog.entry(input.storefront, input.product_id)?;
    if entry.kind != input.kind {
        return Err(StoreValidationError::ProductKind);
    }
    if input.currency.is_some_and(|value| value != entry.currency) {
        return Err(StoreValidationError::Currency);
    }
    if input
        .price_minor
        .is_some_and(|value| value != entry.price_minor)
    {
        return Err(StoreValidationError::Price);
    }
    if input.store_sequence == 0
        || input.observed_at_unix_seconds == 0
        || all_zero(&input.authority_receipt_sha256)
    {
        return Err(StoreValidationError::Authority);
    }
    Ok(VerifiedStoreEvent {
        storefront: input.storefront,
        transaction_id: TransactionId::parse(input.transaction_id)
            .map_err(|_| StoreValidationError::Identifier)?,
        account: input.account.clone(),
        offer: entry.offer,
        currency: entry.currency.clone(),
        price_minor: entry.price_minor,
        purchase_semantics: PurchaseSemantics::OneTimeEntitlement,
        disposition: input.disposition,
        store_sequence: input.store_sequence,
        observed_at_unix_seconds: input.observed_at_unix_seconds,
        authority_receipt_sha256: combined_authority_digest(
            input.storefront,
            input.authority_receipt_sha256,
            entry.price_observation_sha256,
        ),
    })
}

fn valid_identifier(value: &str, maximum: usize) -> bool {
    !value.is_empty()
        && value.len() <= maximum
        && value.chars().all(|character| !character.is_control())
}

fn all_zero(value: &[u8]) -> bool {
    value.iter().all(|byte| *byte == 0)
}

fn combined_authority_digest(
    storefront: Storefront,
    provider_receipt: [u8; 32],
    price_observation: [u8; 32],
) -> [u8; 32] {
    let storefront = match storefront {
        Storefront::AppGallery => b"appgallery".as_slice(),
        Storefront::AppStore => b"app-store".as_slice(),
        Storefront::MicrosoftStore => b"microsoft-store".as_slice(),
        Storefront::ApprovedDirectCheckout => b"approved-direct-checkout".as_slice(),
    };
    let mut digest = Sha256::new();
    digest.update(b"SC-STORE-AUTHORITY-v1\0");
    digest.update((storefront.len() as u32).to_be_bytes());
    digest.update(storefront);
    digest.update(provider_receipt);
    digest.update(price_observation);
    digest.finalize().into()
}

pub(crate) fn canonical_uuid(value: &str) -> bool {
    value.len() == 36
        && value.bytes().enumerate().all(|(index, byte)| match index {
            8 | 13 | 18 | 23 => byte == b'-',
            _ => byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte),
        })
}
