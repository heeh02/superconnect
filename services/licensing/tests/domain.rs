use superconnect_commercial::{verify, Grant, VerifyInput};
use superconnect_license_service_domain::{
    AccountSubject, ApplyError, DeviceEnrollment, DeviceThumbprint, EffectiveGrant,
    EventDisposition, LicenseIssuer, LicenseLedger, Offer, VerifiedStoreEvent,
};

mod support;

const NOW: u64 = 2_000_000_000;
const ISSUER: &str = "https://license.superconnect.test";

fn account() -> AccountSubject {
    AccountSubject::parse("account-1").unwrap()
}

fn event(
    transaction: &str,
    offer: Offer,
    disposition: EventDisposition,
    sequence: u64,
) -> VerifiedStoreEvent {
    support::verified_event(
        &account(),
        transaction,
        offer,
        disposition,
        sequence,
        NOW + sequence,
        sequence as u8,
    )
}

#[test]
fn purchase_upgrade_and_revocation_recompute_effective_grant() {
    let mut ledger = LicenseLedger::default();
    let supporter = ledger
        .apply_store_event(event(
            "supporter-tx",
            Offer::Supporter6,
            EventDisposition::Active,
            1,
        ))
        .unwrap();
    assert_eq!(supporter.effective_grant, Some(EffectiveGrant::Supporter));
    assert_eq!(supporter.grant_version, 1);

    let all_device = ledger
        .apply_store_event(event(
            "all-device-tx",
            Offer::AllDevice66,
            EventDisposition::Active,
            1,
        ))
        .unwrap();
    assert_eq!(all_device.effective_grant, Some(EffectiveGrant::AllDevice));
    assert_eq!(all_device.grant_version, 2);

    let supporter_refund = ledger
        .apply_store_event(event(
            "supporter-tx",
            Offer::Supporter6,
            EventDisposition::Revoked,
            2,
        ))
        .unwrap();
    assert!(!supporter_refund.changed);
    assert_eq!(
        supporter_refund.effective_grant,
        Some(EffectiveGrant::AllDevice)
    );

    let all_device_refund = ledger
        .apply_store_event(event(
            "all-device-tx",
            Offer::AllDevice66,
            EventDisposition::Revoked,
            2,
        ))
        .unwrap();
    assert_eq!(all_device_refund.effective_grant, None);
    assert_eq!(all_device_refund.grant_version, 3);
}

#[test]
fn transaction_identity_and_sequence_fail_closed() {
    let mut ledger = LicenseLedger::default();
    let first = event("tx-1", Offer::Supporter6, EventDisposition::Active, 1);
    let first_outcome = ledger.apply_store_event(first.clone()).unwrap();
    let replay = ledger.apply_store_event(first).unwrap();
    assert!(!replay.changed);
    assert_eq!(
        replay,
        superconnect_license_service_domain::ApplyOutcome {
            changed: false,
            effective_grant: first_outcome.effective_grant,
            grant_version: first_outcome.grant_version,
        }
    );

    let conflict = event("tx-1", Offer::AllDevice66, EventDisposition::Active, 2);
    assert_eq!(
        ledger.apply_store_event(conflict.clone()).unwrap_err(),
        ApplyError::TransactionConflict
    );
}

#[test]
fn issued_token_cross_verifies_and_requires_enrolled_device() {
    let mut ledger = LicenseLedger::default();
    ledger
        .apply_store_event(event(
            "tx-1",
            Offer::Supporter6,
            EventDisposition::Active,
            1,
        ))
        .unwrap();
    let device = DeviceThumbprint([0x44; 32]);
    let issuer = LicenseIssuer::from_private_scalar(ISSUER, "test-key-1", [7; 32]).unwrap();
    assert!(issuer
        .issue(&ledger, &account(), device, NOW, "jti-1")
        .is_err());

    ledger
        .enroll_device(DeviceEnrollment {
            account: account(),
            audience: "com.superconnect.mac".to_owned(),
            thumbprint: device,
            proof_receipt_sha256: [0x55; 32],
            enrolled_at_unix_seconds: NOW,
        })
        .unwrap();
    let token = issuer
        .issue(&ledger, &account(), device, NOW, "jti-1")
        .unwrap();
    let public = issuer.public_key_sec1();
    let verified = verify(VerifyInput {
        token: token.as_bytes(),
        public_key_sec1: &public,
        expected_issuer: ISSUER,
        expected_audience: "com.superconnect.mac",
        device_key_thumbprint: &device.0,
        wall_clock_unix_seconds: NOW,
        last_trusted_server_unix_seconds: NOW,
    })
    .unwrap();
    assert_eq!(verified.grant, Grant::Supporter);
    assert_eq!(verified.grant_version, 1);
}
