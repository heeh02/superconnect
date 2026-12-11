use super::*;

const SESSION_ISSUED_AT: u64 = 1_999_999_900;

fn raw_event() -> VerifiedStoreEvent {
    VerifiedStoreEvent {
        storefront: Storefront::ApprovedDirectCheckout,
        transaction_id: TransactionId::parse("raw-domain-test").unwrap(),
        account: AccountSubject::parse("account-domain-test").unwrap(),
        offer: Offer::Supporter6,
        currency: "CNY".to_owned(),
        price_minor: 600,
        purchase_semantics: PurchaseSemantics::OneTimeEntitlement,
        disposition: EventDisposition::Active,
        store_sequence: 1,
        observed_at_unix_seconds: 2_000_000_000,
        authority_receipt_sha256: [0x44; 32],
    }
}

#[test]
fn defense_in_depth_rejects_price_currency_semantics_and_empty_authority() {
    let cases = [
        {
            let mut event = raw_event();
            event.price_minor = 599;
            (event, ApplyError::Price)
        },
        {
            let mut event = raw_event();
            event.currency = "USD".to_owned();
            (event, ApplyError::Currency)
        },
        {
            let mut event = raw_event();
            event.purchase_semantics = PurchaseSemantics::Subscription;
            (event, ApplyError::PurchaseSemantics)
        },
        {
            let mut event = raw_event();
            event.purchase_semantics = PurchaseSemantics::Consumable;
            (event, ApplyError::PurchaseSemantics)
        },
        {
            let mut event = raw_event();
            event.authority_receipt_sha256 = [0; 32];
            (event, ApplyError::AuthorityReceipt)
        },
    ];
    for (event, expected) in cases {
        assert_eq!(
            LicenseLedger::default().apply_store_event(event),
            Err(expected)
        );
    }
}

#[test]
fn account_deletion_revokes_devices_until_provider_verified_restore() {
    let account = AccountSubject::parse("account-domain-test").unwrap();
    let thumbprint = DeviceThumbprint([0x22; 32]);
    let mut ledger = LicenseLedger::default();
    ledger.apply_store_event(raw_event()).unwrap();
    ledger
        .enroll_device(DeviceEnrollment {
            account: account.clone(),
            audience: "com.superconnect.mac".to_owned(),
            thumbprint,
            proof_receipt_sha256: [0x33; 32],
            enrolled_at_unix_seconds: 2_000_000_001,
        })
        .unwrap();
    assert!(ledger.grant_for_device(&account, thumbprint).is_ok());

    assert_eq!(ledger.delete_account(&account, SESSION_ISSUED_AT), Ok(true));
    assert_eq!(
        ledger.delete_account(&account, SESSION_ISSUED_AT),
        Ok(false)
    );
    let mut ledger = LicenseLedger::from_snapshot(ledger.snapshot()).unwrap();
    assert_eq!(
        ledger.grant_for_device(&account, thumbprint),
        Err(ApplyError::AccountDeleted)
    );

    let mut notification = raw_event();
    notification.store_sequence = 2;
    notification.observed_at_unix_seconds += 1;
    notification.authority_receipt_sha256 = [0x45; 32];
    let outcome = ledger.apply_store_event(notification).unwrap();
    assert_eq!(outcome.effective_grant, None);

    let mut restore = raw_event();
    restore.store_sequence = 2;
    restore.observed_at_unix_seconds += 1;
    restore.authority_receipt_sha256 = [0x45; 32];
    assert_eq!(
        ledger.apply_store_event_for_restore(restore.clone(), SESSION_ISSUED_AT),
        Err(ApplyError::AccountDeleted)
    );
    let outcome = ledger
        .apply_store_event_for_restore(restore, SESSION_ISSUED_AT + 1)
        .unwrap();
    assert_eq!(outcome.effective_grant, Some(EffectiveGrant::Supporter));
    assert_eq!(
        ledger.grant_for_device(&account, thumbprint),
        Err(ApplyError::DeviceProof)
    );
}

#[test]
fn deletion_before_purchase_fences_late_events_until_explicit_restore() {
    let account = AccountSubject::parse("account-domain-test").unwrap();
    let mut ledger = LicenseLedger::default();
    assert_eq!(ledger.delete_account(&account, SESSION_ISSUED_AT), Ok(true));
    let mut ledger = LicenseLedger::from_snapshot(ledger.snapshot()).unwrap();

    assert_eq!(
        ledger
            .apply_store_event(raw_event())
            .unwrap()
            .effective_grant,
        None
    );
    assert_eq!(
        ledger.apply_store_event_for_restore(raw_event(), SESSION_ISSUED_AT),
        Err(ApplyError::AccountDeleted)
    );
    assert_eq!(
        ledger
            .apply_store_event_for_restore(raw_event(), SESSION_ISSUED_AT + 1)
            .unwrap()
            .effective_grant,
        Some(EffectiveGrant::Supporter)
    );
}

#[test]
fn revoked_restore_cannot_clear_deleted_tombstone() {
    let account = AccountSubject::parse("account-domain-test").unwrap();
    let mut ledger = LicenseLedger::default();
    ledger.apply_store_event(raw_event()).unwrap();
    ledger.delete_account(&account, SESSION_ISSUED_AT).unwrap();

    let mut revoked = raw_event();
    revoked.disposition = EventDisposition::Revoked;
    revoked.store_sequence = 2;
    revoked.observed_at_unix_seconds += 1;
    revoked.authority_receipt_sha256 = [0x45; 32];
    assert_eq!(
        ledger
            .apply_store_event_for_restore(revoked, SESSION_ISSUED_AT)
            .unwrap()
            .effective_grant,
        None
    );

    let mut notification = raw_event();
    notification.store_sequence = 3;
    notification.observed_at_unix_seconds += 2;
    notification.authority_receipt_sha256 = [0x46; 32];
    assert_eq!(
        ledger
            .apply_store_event(notification.clone())
            .unwrap()
            .effective_grant,
        None
    );
    assert_eq!(
        ledger.apply_store_event_for_restore(notification.clone(), SESSION_ISSUED_AT),
        Err(ApplyError::AccountDeleted)
    );
    assert_eq!(
        ledger
            .apply_store_event_for_restore(notification, SESSION_ISSUED_AT + 1)
            .unwrap()
            .effective_grant,
        Some(EffectiveGrant::Supporter)
    );
}
