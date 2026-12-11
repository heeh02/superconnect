use superconnect_license_service_domain::{
    admit_approved_direct_checkout, AccountSubject, ApprovedCheckoutClaims,
    ApprovedCheckoutReference, ApprovedCheckoutState, ApprovedCheckoutVerifier,
    AuthenticatedAccount, Offer, StoreEnvironment, StoreProductKind, StoreValidationError,
    Storefront, VerifiedCatalogEntry, VerifiedProductCatalog,
};

#[derive(Clone)]
struct Direct(ApprovedCheckoutClaims);

impl ApprovedCheckoutVerifier for Direct {
    fn verify_checkout(
        &self,
        _reference: &ApprovedCheckoutReference,
    ) -> Result<ApprovedCheckoutClaims, StoreValidationError> {
        Ok(self.0.clone())
    }
}

fn catalog() -> VerifiedProductCatalog {
    VerifiedProductCatalog::new([VerifiedCatalogEntry {
        storefront: Storefront::ApprovedDirectCheckout,
        product_id: "direct-supporter-6".to_owned(),
        offer: Offer::Supporter6,
        kind: StoreProductKind::NonConsumable,
        currency: "CNY".to_owned(),
        price_minor: 600,
        price_observation_sha256: [0x77; 32],
    }])
    .unwrap()
}

#[test]
fn approved_direct_checkout_requires_server_account_and_price_binding() {
    let account = AccountSubject::parse("account-1").unwrap();
    let principal = AuthenticatedAccount::from_verified_subject(account, 1);
    let reference = ApprovedCheckoutReference {
        checkout_session_id: "checkout-session-1".to_owned(),
        expected_account_binding: "account-binding-1".to_owned(),
    };
    let claims = ApprovedCheckoutClaims {
        checkout_session_id: reference.checkout_session_id.clone(),
        transaction_id: "direct-transaction-1".to_owned(),
        account_binding: reference.expected_account_binding.clone(),
        product_id: "direct-supporter-6".to_owned(),
        product_kind: StoreProductKind::NonConsumable,
        environment: StoreEnvironment::Production,
        currency: "CNY".to_owned(),
        price_minor: 600,
        state: ApprovedCheckoutState::Paid,
        authority_sequence: 1,
        observed_at_unix_seconds: 2_000_000_000,
        authority_receipt_sha256: [0x88; 32],
        authority_response_sha256: [0x88; 32],
    };
    let event =
        admit_approved_direct_checkout(&Direct(claims.clone()), &catalog(), &principal, &reference)
            .unwrap();
    assert_eq!(event.offer(), Offer::Supporter6);
    assert_eq!(event.storefront(), Storefront::ApprovedDirectCheckout);

    let mut sandbox = claims.clone();
    sandbox.environment = StoreEnvironment::Sandbox;
    assert_eq!(
        admit_approved_direct_checkout(&Direct(sandbox), &catalog(), &principal, &reference).err(),
        Some(StoreValidationError::Environment)
    );

    let mut wrong = claims;
    wrong.account_binding = "other-account".to_owned();
    assert_eq!(
        admit_approved_direct_checkout(&Direct(wrong), &catalog(), &principal, &reference)
            .unwrap_err(),
        StoreValidationError::AccountBinding
    );
}
