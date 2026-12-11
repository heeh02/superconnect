use superconnect_license_service_domain::{
    admit_approved_direct_checkout, AccountSubject, ApprovedCheckoutClaims,
    ApprovedCheckoutReference, ApprovedCheckoutState, ApprovedCheckoutVerifier,
    AuthenticatedAccount, EventDisposition, Offer, StoreEnvironment, StoreProductKind,
    StoreValidationError, Storefront, VerifiedCatalogEntry, VerifiedProductCatalog,
    VerifiedStoreEvent,
};

struct FixtureVerifier(ApprovedCheckoutClaims);

impl ApprovedCheckoutVerifier for FixtureVerifier {
    fn verify_checkout(
        &self,
        _reference: &ApprovedCheckoutReference,
    ) -> Result<ApprovedCheckoutClaims, StoreValidationError> {
        Ok(self.0.clone())
    }
}

pub fn verified_event(
    account: &AccountSubject,
    transaction_id: &str,
    offer: Offer,
    disposition: EventDisposition,
    sequence: u64,
    observed_at_unix_seconds: u64,
    receipt_byte: u8,
) -> VerifiedStoreEvent {
    let product_id = match offer {
        Offer::Supporter6 => "fixture-supporter-6",
        Offer::AllDevice66 => "fixture-all-device-66",
    };
    let price = offer.expected_price_minor();
    let catalog = VerifiedProductCatalog::new([VerifiedCatalogEntry {
        storefront: Storefront::ApprovedDirectCheckout,
        product_id: product_id.to_owned(),
        offer,
        kind: StoreProductKind::NonConsumable,
        currency: "CNY".to_owned(),
        price_minor: price,
        price_observation_sha256: [0xa5; 32],
    }])
    .expect("fixture catalog");
    let reference = ApprovedCheckoutReference {
        checkout_session_id: format!("session-{transaction_id}"),
        expected_account_binding: account.as_str().to_owned(),
    };
    let claims = ApprovedCheckoutClaims {
        checkout_session_id: reference.checkout_session_id.clone(),
        transaction_id: transaction_id.to_owned(),
        account_binding: reference.expected_account_binding.clone(),
        product_id: product_id.to_owned(),
        product_kind: StoreProductKind::NonConsumable,
        environment: StoreEnvironment::Production,
        currency: "CNY".to_owned(),
        price_minor: price,
        state: match disposition {
            EventDisposition::Active => ApprovedCheckoutState::Paid,
            EventDisposition::Revoked => ApprovedCheckoutState::Revoked,
        },
        authority_sequence: sequence,
        observed_at_unix_seconds,
        authority_receipt_sha256: [receipt_byte; 32],
        authority_response_sha256: [receipt_byte; 32],
    };
    admit_approved_direct_checkout(
        &FixtureVerifier(claims),
        &catalog,
        &AuthenticatedAccount::from_verified_subject(account.clone(), 1),
        &reference,
    )
    .expect("fixture admission")
}
