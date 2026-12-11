use superconnect_license_service_domain::{
    admit_app_gallery, admit_app_store, admit_microsoft_store, AccountSubject,
    AppGalleryApplication, AppGalleryOrderClaims, AppGalleryOrderQuery, AppGalleryOrderReference,
    AppGalleryOrderVerifier, AppGalleryPurchaseState, AppStoreJwsVerifier, AppStoreOwnership,
    AppStoreTransactionClaims, AppStoreTransactionReference, AuthenticatedAccount,
    EventDisposition, MicrosoftCollectionClaims, MicrosoftCollectionReference,
    MicrosoftCollectionsVerifier, MicrosoftOwnership, MicrosoftStatus, Offer, StoreEnvironment,
    StoreProductKind, StoreValidationError, Storefront, VerifiedCatalogEntry,
    VerifiedProductCatalog,
};

const APPLE_SUPPORTER: &str = "com.superconnect.commercial.supporter6.v1";
const APP_GALLERY_ALL_DEVICE: &str = "com.superconnect.commercial.all-device66.v1";
const MICROSOFT_SUPPORTER: &str = "superconnect-supporter-6-v1";

fn account() -> AccountSubject {
    AccountSubject::parse("account-1").unwrap()
}

fn principal() -> AuthenticatedAccount {
    AuthenticatedAccount::from_verified_subject(account(), 1)
}

fn catalog() -> VerifiedProductCatalog {
    VerifiedProductCatalog::new([
        VerifiedCatalogEntry {
            storefront: Storefront::AppStore,
            product_id: APPLE_SUPPORTER.to_owned(),
            offer: Offer::Supporter6,
            kind: StoreProductKind::NonConsumable,
            currency: "CNY".to_owned(),
            price_minor: 600,
            price_observation_sha256: [0x11; 32],
        },
        VerifiedCatalogEntry {
            storefront: Storefront::AppGallery,
            product_id: APP_GALLERY_ALL_DEVICE.to_owned(),
            offer: Offer::AllDevice66,
            kind: StoreProductKind::NonConsumable,
            currency: "CNY".to_owned(),
            price_minor: 6600,
            price_observation_sha256: [0x22; 32],
        },
        VerifiedCatalogEntry {
            storefront: Storefront::MicrosoftStore,
            product_id: MICROSOFT_SUPPORTER.to_owned(),
            offer: Offer::Supporter6,
            kind: StoreProductKind::Durable,
            currency: "CNY".to_owned(),
            price_minor: 600,
            price_observation_sha256: [0x33; 32],
        },
    ])
    .unwrap()
}

#[derive(Clone)]
struct Apple(AppStoreTransactionClaims);

impl AppStoreJwsVerifier for Apple {
    fn verify_transaction(
        &self,
        _reference: &AppStoreTransactionReference,
    ) -> Result<AppStoreTransactionClaims, StoreValidationError> {
        Ok(self.0.clone())
    }
}

fn apple_claims() -> AppStoreTransactionClaims {
    AppStoreTransactionClaims {
        environment: StoreEnvironment::Production,
        bundle_id: "com.superconnect.ipad".to_owned(),
        transaction_id: "apple-transaction-1".to_owned(),
        app_account_token: Some("550e8400-e29b-41d4-a716-446655440000".to_owned()),
        product_id: APPLE_SUPPORTER.to_owned(),
        product_kind: StoreProductKind::NonConsumable,
        ownership: AppStoreOwnership::Purchased,
        quantity: 1,
        currency: "CNY".to_owned(),
        price_milliunits: 6_000,
        signed_date_millis: 2_000_000_000_000,
        revocation_date_millis: None,
        authority_jws_sha256: [0x44; 32],
    }
}

fn apple_reference() -> AppStoreTransactionReference {
    AppStoreTransactionReference {
        transaction_id: "apple-transaction-1".to_owned(),
        expected_app_account_token: "550e8400-e29b-41d4-a716-446655440000".to_owned(),
    }
}

#[test]
fn apple_verified_non_consumable_maps_milliunits_and_revocation() {
    let active = admit_app_store(
        &Apple(apple_claims()),
        &catalog(),
        &principal(),
        &apple_reference(),
    )
    .unwrap();
    assert_eq!(active.storefront(), Storefront::AppStore);
    assert_eq!(active.offer(), Offer::Supporter6);
    assert_eq!(active.price_minor(), 600);
    assert_eq!(active.disposition(), EventDisposition::Active);

    let mut revoked = apple_claims();
    revoked.revocation_date_millis = Some(2_000_000_000_001);
    revoked.signed_date_millis = 2_000_000_000_002;
    assert_eq!(
        admit_app_store(
            &Apple(revoked),
            &catalog(),
            &principal(),
            &apple_reference()
        )
        .unwrap()
        .disposition(),
        EventDisposition::Revoked
    );
}

#[test]
fn apple_sandbox_family_subscription_binding_and_price_fail_closed() {
    for (claims, expected) in [
        (
            {
                let mut v = apple_claims();
                v.environment = StoreEnvironment::Sandbox;
                v
            },
            StoreValidationError::Environment,
        ),
        (
            {
                let mut v = apple_claims();
                v.ownership = AppStoreOwnership::FamilyShared;
                v
            },
            StoreValidationError::ProductKind,
        ),
        (
            {
                let mut v = apple_claims();
                v.product_kind = StoreProductKind::Subscription;
                v
            },
            StoreValidationError::ProductKind,
        ),
        (
            {
                let mut v = apple_claims();
                v.app_account_token = Some("other".to_owned());
                v
            },
            StoreValidationError::AccountBinding,
        ),
        (
            {
                let mut v = apple_claims();
                v.price_milliunits = 5_990;
                v
            },
            StoreValidationError::Price,
        ),
    ] {
        assert_eq!(
            admit_app_store(
                &Apple(claims.clone()),
                &catalog(),
                &principal(),
                &apple_reference()
            )
            .unwrap_err(),
            expected
        );
    }
}

#[derive(Clone)]
struct Huawei(AppGalleryOrderClaims);

impl AppGalleryOrderVerifier for Huawei {
    fn verify_order(
        &self,
        _query: &AppGalleryOrderQuery<'_>,
    ) -> Result<AppGalleryOrderClaims, StoreValidationError> {
        Ok(self.0.clone())
    }
}

fn huawei_claims() -> AppGalleryOrderClaims {
    AppGalleryOrderClaims {
        environment: StoreEnvironment::Production,
        application: AppGalleryApplication::HarmonyOs,
        purchase_token: "huawei-token".to_owned(),
        purchase_order_id: "huawei-order-1".to_owned(),
        product_id: APP_GALLERY_ALL_DEVICE.to_owned(),
        product_kind: StoreProductKind::NonConsumable,
        account_binding: "account-binding-1".to_owned(),
        currency: "CNY".to_owned(),
        price_minor: 6600,
        state: AppGalleryPurchaseState::Purchased,
        authority_sequence: 7,
        observed_at_unix_seconds: 2_000_000_000,
        authority_response_sha256: [0x55; 32],
    }
}

fn huawei_reference() -> AppGalleryOrderReference {
    AppGalleryOrderReference {
        application: AppGalleryApplication::HarmonyOs,
        purchase_order_id: "huawei-order-1".to_owned(),
        purchase_token: "huawei-token".to_owned(),
        product_id: APP_GALLERY_ALL_DEVICE.to_owned(),
        expected_account_binding: "account-binding-1".to_owned(),
    }
}

#[test]
fn appgallery_verified_non_consumable_maps_purchase_and_refund() {
    let active = admit_app_gallery(
        &Huawei(huawei_claims()),
        &catalog(),
        &principal(),
        &huawei_reference(),
    )
    .unwrap();
    assert_eq!(active.storefront(), Storefront::AppGallery);
    assert_eq!(active.offer(), Offer::AllDevice66);
    assert_eq!(active.disposition(), EventDisposition::Active);

    let mut refunded = huawei_claims();
    refunded.state = AppGalleryPurchaseState::Refunded;
    refunded.authority_sequence = 8;
    assert_eq!(
        admit_app_gallery(
            &Huawei(refunded),
            &catalog(),
            &principal(),
            &huawei_reference()
        )
        .unwrap()
        .disposition(),
        EventDisposition::Revoked
    );
}

#[test]
fn appgallery_wrong_app_account_consumable_price_and_sandbox_fail_closed() {
    for (claims, expected) in [
        (
            {
                let mut v = huawei_claims();
                v.application = AppGalleryApplication::Android;
                v
            },
            StoreValidationError::Application,
        ),
        (
            {
                let mut v = huawei_claims();
                v.purchase_order_id = "other-order".to_owned();
                v
            },
            StoreValidationError::Application,
        ),
        (
            {
                let mut v = huawei_claims();
                v.account_binding = "other".to_owned();
                v
            },
            StoreValidationError::AccountBinding,
        ),
        (
            {
                let mut v = huawei_claims();
                v.product_kind = StoreProductKind::Consumable;
                v
            },
            StoreValidationError::ProductKind,
        ),
        (
            {
                let mut v = huawei_claims();
                v.price_minor = 66;
                v
            },
            StoreValidationError::Price,
        ),
        (
            {
                let mut v = huawei_claims();
                v.environment = StoreEnvironment::Sandbox;
                v
            },
            StoreValidationError::Environment,
        ),
    ] {
        assert_eq!(
            admit_app_gallery(
                &Huawei(claims),
                &catalog(),
                &principal(),
                &huawei_reference()
            )
            .unwrap_err(),
            expected
        );
    }
}

#[derive(Clone)]
struct Microsoft(MicrosoftCollectionClaims);

impl MicrosoftCollectionsVerifier for Microsoft {
    fn query_durable(
        &self,
        _reference: &MicrosoftCollectionReference,
    ) -> Result<MicrosoftCollectionClaims, StoreValidationError> {
        Ok(self.0.clone())
    }
}

fn microsoft_claims() -> MicrosoftCollectionClaims {
    MicrosoftCollectionClaims {
        environment: StoreEnvironment::Production,
        local_ticket_reference: "account-ticket-1".to_owned(),
        in_app_offer_token: MICROSOFT_SUPPORTER.to_owned(),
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
        authority_response_sha256: [0x66; 32],
    }
}

fn microsoft_reference() -> MicrosoftCollectionReference {
    MicrosoftCollectionReference {
        store_id_key: "opaque-store-id-key".to_owned(),
        local_ticket_reference: "account-ticket-1".to_owned(),
        expected_offer_token: MICROSOFT_SUPPORTER.to_owned(),
    }
}

#[test]
fn microsoft_durable_uses_verified_catalog_price_and_revocation_status() {
    let active = admit_microsoft_store(
        &Microsoft(microsoft_claims()),
        &catalog(),
        &principal(),
        &microsoft_reference(),
    )
    .unwrap();
    assert_eq!(active.storefront(), Storefront::MicrosoftStore);
    assert_eq!(active.offer(), Offer::Supporter6);
    assert_eq!(active.price_minor(), 600);
    assert_ne!(active.authority_receipt_sha256(), &[0x66; 32]);

    let mut revoked = microsoft_claims();
    revoked.status = MicrosoftStatus::Revoked;
    revoked.modified_at_unix_millis += 1;
    assert_eq!(
        admit_microsoft_store(
            &Microsoft(revoked),
            &catalog(),
            &principal(),
            &microsoft_reference()
        )
        .unwrap()
        .disposition(),
        EventDisposition::Revoked
    );
}

#[test]
fn microsoft_consumable_wrong_owner_ticket_offer_and_sandbox_fail_closed() {
    for (claims, expected) in [
        (
            {
                let mut v = microsoft_claims();
                v.product_kind = StoreProductKind::Consumable;
                v
            },
            StoreValidationError::ProductKind,
        ),
        (
            {
                let mut v = microsoft_claims();
                v.ownership = MicrosoftOwnership::Other;
                v
            },
            StoreValidationError::ProductKind,
        ),
        (
            {
                let mut v = microsoft_claims();
                v.local_ticket_reference = "other".to_owned();
                v
            },
            StoreValidationError::AccountBinding,
        ),
        (
            {
                let mut v = microsoft_claims();
                v.in_app_offer_token = "other".to_owned();
                v
            },
            StoreValidationError::Product,
        ),
        (
            {
                let mut v = microsoft_claims();
                v.environment = StoreEnvironment::Sandbox;
                v
            },
            StoreValidationError::Environment,
        ),
        (
            {
                let mut v = microsoft_claims();
                v.end_at_unix_millis = v.queried_at_unix_millis;
                v
            },
            StoreValidationError::Time,
        ),
    ] {
        assert_eq!(
            admit_microsoft_store(
                &Microsoft(claims),
                &catalog(),
                &principal(),
                &microsoft_reference()
            )
            .unwrap_err(),
            expected
        );
    }
}

#[test]
fn catalog_rejects_unverified_price_evidence_wrong_price_and_runtime_666_shape() {
    for entry in [
        VerifiedCatalogEntry {
            storefront: Storefront::AppStore,
            product_id: APPLE_SUPPORTER.to_owned(),
            offer: Offer::Supporter6,
            kind: StoreProductKind::NonConsumable,
            currency: "CNY".to_owned(),
            price_minor: 600,
            price_observation_sha256: [0; 32],
        },
        VerifiedCatalogEntry {
            storefront: Storefront::AppStore,
            product_id: "custom-request-666".to_owned(),
            offer: Offer::Supporter6,
            kind: StoreProductKind::NonConsumable,
            currency: "CNY".to_owned(),
            price_minor: 66_600,
            price_observation_sha256: [1; 32],
        },
    ] {
        assert_eq!(
            VerifiedProductCatalog::new([entry]).unwrap_err(),
            StoreValidationError::Catalog
        );
    }
}
