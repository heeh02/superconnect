//! Compose authenticated account bindings, provider verification and Store semantic admission.

use crate::api::{
    AuthenticatedAccount, StoreEventGateway, StoreGatewayError, StoreReferenceRequest,
    StoreReferenceView,
};
use crate::domain::{AccountSubject, VerifiedStoreEvent};
use crate::store_validation::{
    admit_app_gallery, admit_app_store, admit_approved_direct_checkout, admit_microsoft_store,
    AppGalleryOrderReference, AppGalleryOrderVerifier, AppStoreJwsVerifier,
    AppStoreTransactionReference, ApprovedCheckoutReference, ApprovedCheckoutVerifier,
    MicrosoftCollectionReference, MicrosoftCollectionsVerifier, StoreValidationError,
    VerifiedProductCatalog,
};
use zeroize::Zeroize;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum StoreAccountBindingError {
    Missing,
    Unavailable,
}

pub struct StoreAccountBinding(String);

impl StoreAccountBinding {
    pub fn from_verified(value: String) -> Result<Self, StoreAccountBindingError> {
        Self::with_limit(value, 256)
    }

    pub fn from_verified_store_id_key(value: String) -> Result<Self, StoreAccountBindingError> {
        Self::with_limit(value, 16 * 1024)
    }

    fn with_limit(value: String, maximum: usize) -> Result<Self, StoreAccountBindingError> {
        if value.is_empty()
            || value.len() > maximum
            || value.chars().any(|character| character.is_control())
        {
            return Err(StoreAccountBindingError::Missing);
        }
        Ok(Self(value))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl Drop for StoreAccountBinding {
    fn drop(&mut self) {
        self.0.zeroize();
    }
}

pub trait StoreAccountBindings: Send + Sync + 'static {
    fn app_store_account_token(
        &self,
        account: &AccountSubject,
    ) -> Result<StoreAccountBinding, StoreAccountBindingError>;

    fn app_gallery_account_binding(
        &self,
        account: &AccountSubject,
    ) -> Result<StoreAccountBinding, StoreAccountBindingError>;

    fn microsoft_ticket_reference(
        &self,
        account: &AccountSubject,
    ) -> Result<StoreAccountBinding, StoreAccountBindingError>;

    fn microsoft_store_id_key(
        &self,
        account: &AccountSubject,
    ) -> Result<StoreAccountBinding, StoreAccountBindingError>;

    fn direct_checkout_account_binding(
        &self,
        account: &AccountSubject,
    ) -> Result<StoreAccountBinding, StoreAccountBindingError>;
}

pub struct CompositeStoreEventGateway<B, A, H, M, D> {
    catalog: VerifiedProductCatalog,
    bindings: B,
    app_store: A,
    app_gallery: H,
    microsoft: M,
    direct: D,
}

/// Direct-checkout-only gateway for the production service composition. The authenticated opaque
/// account subject is the expected provider-email binding; no client-supplied account field is
/// accepted and no other Store provider is constructed on this path.
pub struct DirectCheckoutStoreEventGateway<V> {
    catalog: VerifiedProductCatalog,
    verifier: V,
}

impl<V> DirectCheckoutStoreEventGateway<V> {
    pub fn new(catalog: VerifiedProductCatalog, verifier: V) -> Self {
        Self { catalog, verifier }
    }
}

impl<V> StoreEventGateway for DirectCheckoutStoreEventGateway<V>
where
    V: ApprovedCheckoutVerifier + Send + Sync + 'static,
{
    fn verify(
        &self,
        principal: &AuthenticatedAccount,
        request: &StoreReferenceRequest,
    ) -> Result<VerifiedStoreEvent, StoreGatewayError> {
        let StoreReferenceView::ApprovedDirectCheckout {
            checkout_session_id,
        } = request.view()
        else {
            return Err(StoreGatewayError::Input);
        };
        admit_approved_direct_checkout(
            &self.verifier,
            &self.catalog,
            principal,
            &ApprovedCheckoutReference {
                checkout_session_id: checkout_session_id.to_owned(),
                expected_account_binding: principal.subject().as_str().to_owned(),
            },
        )
        .map_err(map_validation)
    }
}

impl<B, A, H, M, D> CompositeStoreEventGateway<B, A, H, M, D> {
    pub fn new(
        catalog: VerifiedProductCatalog,
        bindings: B,
        app_store: A,
        app_gallery: H,
        microsoft: M,
        direct: D,
    ) -> Self {
        Self {
            catalog,
            bindings,
            app_store,
            app_gallery,
            microsoft,
            direct,
        }
    }
}

impl<B, A, H, M, D> StoreEventGateway for CompositeStoreEventGateway<B, A, H, M, D>
where
    B: StoreAccountBindings,
    A: AppStoreJwsVerifier + Send + Sync + 'static,
    H: AppGalleryOrderVerifier + Send + Sync + 'static,
    M: MicrosoftCollectionsVerifier + Send + Sync + 'static,
    D: ApprovedCheckoutVerifier + Send + Sync + 'static,
{
    fn verify(
        &self,
        principal: &AuthenticatedAccount,
        request: &StoreReferenceRequest,
    ) -> Result<VerifiedStoreEvent, StoreGatewayError> {
        let account = principal.subject();
        match request.view() {
            StoreReferenceView::AppStore { transaction_id } => {
                let binding = self
                    .bindings
                    .app_store_account_token(account)
                    .map_err(map_binding)?;
                admit_app_store(
                    &self.app_store,
                    &self.catalog,
                    principal,
                    &AppStoreTransactionReference {
                        transaction_id: transaction_id.to_owned(),
                        expected_app_account_token: binding.as_str().to_owned(),
                    },
                )
                .map_err(map_validation)
            }
            StoreReferenceView::AppGallery {
                application,
                purchase_order_id,
                purchase_token,
                product_id,
            } => {
                let binding = self
                    .bindings
                    .app_gallery_account_binding(account)
                    .map_err(map_binding)?;
                admit_app_gallery(
                    &self.app_gallery,
                    &self.catalog,
                    principal,
                    &AppGalleryOrderReference {
                        application,
                        purchase_order_id: purchase_order_id.to_owned(),
                        purchase_token: purchase_token.to_owned(),
                        product_id: product_id.to_owned(),
                        expected_account_binding: binding.as_str().to_owned(),
                    },
                )
                .map_err(map_validation)
            }
            StoreReferenceView::MicrosoftStore { offer_token } => {
                let binding = self
                    .bindings
                    .microsoft_ticket_reference(account)
                    .map_err(map_binding)?;
                let store_id_key = self
                    .bindings
                    .microsoft_store_id_key(account)
                    .map_err(map_binding)?;
                admit_microsoft_store(
                    &self.microsoft,
                    &self.catalog,
                    principal,
                    &MicrosoftCollectionReference {
                        store_id_key: store_id_key.as_str().to_owned(),
                        local_ticket_reference: binding.as_str().to_owned(),
                        expected_offer_token: offer_token.to_owned(),
                    },
                )
                .map_err(map_validation)
            }
            StoreReferenceView::ApprovedDirectCheckout {
                checkout_session_id,
            } => {
                let binding = self
                    .bindings
                    .direct_checkout_account_binding(account)
                    .map_err(map_binding)?;
                admit_approved_direct_checkout(
                    &self.direct,
                    &self.catalog,
                    principal,
                    &ApprovedCheckoutReference {
                        checkout_session_id: checkout_session_id.to_owned(),
                        expected_account_binding: binding.as_str().to_owned(),
                    },
                )
                .map_err(map_validation)
            }
        }
    }
}

fn map_binding(error: StoreAccountBindingError) -> StoreGatewayError {
    match error {
        StoreAccountBindingError::Missing => StoreGatewayError::Rejected,
        StoreAccountBindingError::Unavailable => StoreGatewayError::Unavailable,
    }
}

fn map_validation(error: StoreValidationError) -> StoreGatewayError {
    match error {
        StoreValidationError::Identifier => StoreGatewayError::Input,
        StoreValidationError::Unavailable => StoreGatewayError::Unavailable,
        _ => StoreGatewayError::Rejected,
    }
}
