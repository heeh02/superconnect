use superconnect_license_service_domain::{
    AccountSubject, AppGalleryApplication, AppGalleryOrderClaims, AppGalleryOrderQuery,
    AppGalleryOrderVerifier, AppGalleryPurchaseState, AppStoreJwsVerifier, AppStoreOwnership,
    AppStoreTransactionClaims, AppStoreTransactionReference, ApprovedCheckoutClaims,
    ApprovedCheckoutReference, ApprovedCheckoutState, ApprovedCheckoutVerifier,
    AuthenticatedAccount, CompositeStoreEventGateway, MicrosoftCollectionClaims,
    MicrosoftCollectionReference, MicrosoftCollectionsVerifier, MicrosoftOwnership,
    MicrosoftStatus, Offer, StoreAccountBinding, StoreAccountBindingError, StoreAccountBindings,
    StoreEnvironment, StoreEventGateway, StoreGatewayError, StoreProductKind,
    StoreReferenceRequest, StoreValidationError, Storefront, VerifiedCatalogEntry,
    VerifiedProductCatalog,
};

const APPLE: &str = "com.superconnect.commercial.supporter6.v1";
const HUAWEI: &str = "com.superconnect.commercial.all-device66.v1";
const MICROSOFT: &str = "superconnect-supporter-6-v1";
const DIRECT: &str = "direct-supporter-6";
const TOKEN: &str = "550e8400-e29b-41d4-a716-446655440000";

struct Bindings(Option<StoreAccountBindingError>);

impl Bindings {
    fn value(&self, value: &str) -> Result<StoreAccountBinding, StoreAccountBindingError> {
        match self.0 {
            Some(error) => Err(error),
            None => StoreAccountBinding::from_verified(value.to_owned()),
        }
    }
}

impl StoreAccountBindings for Bindings {
    fn app_store_account_token(
        &self,
        _account: &AccountSubject,
    ) -> Result<StoreAccountBinding, StoreAccountBindingError> {
        self.value(TOKEN)
    }

    fn app_gallery_account_binding(
        &self,
        _account: &AccountSubject,
    ) -> Result<StoreAccountBinding, StoreAccountBindingError> {
        self.value("account-binding")
    }

    fn microsoft_ticket_reference(
        &self,
        _account: &AccountSubject,
    ) -> Result<StoreAccountBinding, StoreAccountBindingError> {
        self.value("ticket-reference")
    }

    fn microsoft_store_id_key(
        &self,
        _account: &AccountSubject,
    ) -> Result<StoreAccountBinding, StoreAccountBindingError> {
        self.value("store-id-key")
    }

    fn direct_checkout_account_binding(
        &self,
        _account: &AccountSubject,
    ) -> Result<StoreAccountBinding, StoreAccountBindingError> {
        self.value("direct-binding")
    }
}

struct Apple(Result<AppStoreTransactionClaims, StoreValidationError>);
impl AppStoreJwsVerifier for Apple {
    fn verify_transaction(
        &self,
        _reference: &AppStoreTransactionReference,
    ) -> Result<AppStoreTransactionClaims, StoreValidationError> {
        self.0.clone()
    }
}

struct Huawei(Result<AppGalleryOrderClaims, StoreValidationError>);
impl AppGalleryOrderVerifier for Huawei {
    fn verify_order(
        &self,
        _query: &AppGalleryOrderQuery<'_>,
    ) -> Result<AppGalleryOrderClaims, StoreValidationError> {
        self.0.clone()
    }
}

struct Microsoft(Result<MicrosoftCollectionClaims, StoreValidationError>);
impl MicrosoftCollectionsVerifier for Microsoft {
    fn query_durable(
        &self,
        _reference: &MicrosoftCollectionReference,
    ) -> Result<MicrosoftCollectionClaims, StoreValidationError> {
        self.0.clone()
    }
}

struct Direct(Result<ApprovedCheckoutClaims, StoreValidationError>);
impl ApprovedCheckoutVerifier for Direct {
    fn verify_checkout(
        &self,
        _reference: &ApprovedCheckoutReference,
    ) -> Result<ApprovedCheckoutClaims, StoreValidationError> {
        self.0.clone()
    }
}

fn principal() -> AuthenticatedAccount {
    AuthenticatedAccount::from_verified_subject(AccountSubject::parse("account-1").unwrap(), 1)
}

fn catalog() -> VerifiedProductCatalog {
    VerifiedProductCatalog::new([
        entry(
            Storefront::AppStore,
            APPLE,
            Offer::Supporter6,
            StoreProductKind::NonConsumable,
            1,
        ),
        entry(
            Storefront::AppGallery,
            HUAWEI,
            Offer::AllDevice66,
            StoreProductKind::NonConsumable,
            2,
        ),
        entry(
            Storefront::MicrosoftStore,
            MICROSOFT,
            Offer::Supporter6,
            StoreProductKind::Durable,
            3,
        ),
        entry(
            Storefront::ApprovedDirectCheckout,
            DIRECT,
            Offer::Supporter6,
            StoreProductKind::NonConsumable,
            4,
        ),
    ])
    .unwrap()
}

fn entry(
    storefront: Storefront,
    product_id: &str,
    offer: Offer,
    kind: StoreProductKind,
    marker: u8,
) -> VerifiedCatalogEntry {
    VerifiedCatalogEntry {
        storefront,
        product_id: product_id.to_owned(),
        offer,
        kind,
        currency: "CNY".to_owned(),
        price_minor: offer.expected_price_minor(),
        price_observation_sha256: [marker; 32],
    }
}

fn gateway(
    binding_error: Option<StoreAccountBindingError>,
    apple_error: Option<StoreValidationError>,
) -> CompositeStoreEventGateway<Bindings, Apple, Huawei, Microsoft, Direct> {
    CompositeStoreEventGateway::new(
        catalog(),
        Bindings(binding_error),
        Apple(apple_error.map_or_else(|| Ok(apple_claims()), Err)),
        Huawei(Ok(huawei_claims())),
        Microsoft(Ok(microsoft_claims())),
        Direct(Ok(direct_claims())),
    )
}

#[test]
fn composite_gateway_routes_all_minimal_references_to_typed_admission() {
    let values = [
        (br#"{"storefront":"app-store","transactionId":"apple-tx"}"#.as_slice(), Storefront::AppStore, Offer::Supporter6),
        (br#"{"storefront":"appgallery","application":"harmonyos","purchaseOrderId":"huawei-order","purchaseToken":"huawei-token","productId":"com.superconnect.commercial.all-device66.v1"}"#.as_slice(), Storefront::AppGallery, Offer::AllDevice66),
        (br#"{"storefront":"microsoft-store","offerToken":"superconnect-supporter-6-v1"}"#.as_slice(), Storefront::MicrosoftStore, Offer::Supporter6),
        (br#"{"storefront":"approved-direct-checkout","checkoutSessionId":"direct-session"}"#.as_slice(), Storefront::ApprovedDirectCheckout, Offer::Supporter6),
    ];
    let gateway = gateway(None, None);
    for (raw, storefront, offer) in values {
        let event = gateway
            .verify(&principal(), &StoreReferenceRequest::decode(raw).unwrap())
            .unwrap();
        assert_eq!(event.storefront(), storefront);
        assert_eq!(event.offer(), offer);
    }
}

#[test]
fn missing_or_unavailable_account_binding_and_provider_failure_are_distinct() {
    let request =
        StoreReferenceRequest::decode(br#"{"storefront":"app-store","transactionId":"apple-tx"}"#)
            .unwrap();
    assert_eq!(
        gateway(Some(StoreAccountBindingError::Missing), None)
            .verify(&principal(), &request)
            .unwrap_err(),
        StoreGatewayError::Rejected
    );
    assert_eq!(
        gateway(Some(StoreAccountBindingError::Unavailable), None)
            .verify(&principal(), &request)
            .unwrap_err(),
        StoreGatewayError::Unavailable
    );
    assert_eq!(
        gateway(None, Some(StoreValidationError::Unavailable))
            .verify(&principal(), &request)
            .unwrap_err(),
        StoreGatewayError::Unavailable
    );
    assert_eq!(
        gateway(None, Some(StoreValidationError::Identifier))
            .verify(&principal(), &request)
            .unwrap_err(),
        StoreGatewayError::Input
    );
}

#[test]
fn account_binding_and_store_id_key_have_separate_size_bounds() {
    assert!(StoreAccountBinding::from_verified("x".repeat(256)).is_ok());
    assert_eq!(
        StoreAccountBinding::from_verified("x".repeat(257)).err(),
        Some(StoreAccountBindingError::Missing)
    );
    assert!(StoreAccountBinding::from_verified_store_id_key("x".repeat(16 * 1024)).is_ok());
    assert_eq!(
        StoreAccountBinding::from_verified_store_id_key("x".repeat(16 * 1024 + 1)).err(),
        Some(StoreAccountBindingError::Missing)
    );
}

fn apple_claims() -> AppStoreTransactionClaims {
    AppStoreTransactionClaims {
        environment: StoreEnvironment::Production,
        bundle_id: "com.superconnect.ipad".to_owned(),
        transaction_id: "apple-tx".to_owned(),
        app_account_token: Some(TOKEN.to_owned()),
        product_id: APPLE.to_owned(),
        product_kind: StoreProductKind::NonConsumable,
        ownership: AppStoreOwnership::Purchased,
        quantity: 1,
        currency: "CNY".to_owned(),
        price_milliunits: 6000,
        signed_date_millis: 2_000_000_000_000,
        revocation_date_millis: None,
        authority_jws_sha256: [5; 32],
    }
}

fn huawei_claims() -> AppGalleryOrderClaims {
    AppGalleryOrderClaims {
        environment: StoreEnvironment::Production,
        application: AppGalleryApplication::HarmonyOs,
        purchase_token: "huawei-token".to_owned(),
        purchase_order_id: "huawei-order".to_owned(),
        product_id: HUAWEI.to_owned(),
        product_kind: StoreProductKind::NonConsumable,
        account_binding: "account-binding".to_owned(),
        currency: "CNY".to_owned(),
        price_minor: 6600,
        state: AppGalleryPurchaseState::Purchased,
        authority_sequence: 1,
        observed_at_unix_seconds: 2_000_000_000,
        authority_response_sha256: [6; 32],
    }
}

fn microsoft_claims() -> MicrosoftCollectionClaims {
    MicrosoftCollectionClaims {
        environment: StoreEnvironment::Production,
        local_ticket_reference: "ticket-reference".to_owned(),
        in_app_offer_token: MICROSOFT.to_owned(),
        product_id: "9N-SUPERCONNECT".to_owned(),
        sku_id: "0010".to_owned(),
        transaction_id: "00000000-0000-4000-8000-000000000001".to_owned(),
        product_kind: StoreProductKind::Durable,
        ownership: MicrosoftOwnership::OwnedByBeneficiary,
        sku_type: "Full".to_owned(),
        status: MicrosoftStatus::Active,
        start_at_unix_millis: 1_900_000_000_000,
        end_at_unix_millis: 4_102_444_800_000,
        queried_at_unix_millis: 2_000_000_000_100,
        modified_at_unix_millis: 2_000_000_000_000,
        authority_response_sha256: [7; 32],
    }
}

fn direct_claims() -> ApprovedCheckoutClaims {
    ApprovedCheckoutClaims {
        checkout_session_id: "direct-session".to_owned(),
        transaction_id: "direct-transaction".to_owned(),
        account_binding: "direct-binding".to_owned(),
        product_id: DIRECT.to_owned(),
        product_kind: StoreProductKind::NonConsumable,
        environment: StoreEnvironment::Production,
        currency: "CNY".to_owned(),
        price_minor: 600,
        state: ApprovedCheckoutState::Paid,
        authority_sequence: 1,
        observed_at_unix_seconds: 2_000_000_000,
        authority_receipt_sha256: [8; 32],
        authority_response_sha256: [8; 32],
    }
}
