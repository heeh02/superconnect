use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

mod snapshot;
pub(crate) use snapshot::LicenseLedgerSnapshot;
#[cfg(test)]
mod tests;

const MAX_IDENTIFIER_BYTES: usize = 256;

#[derive(Clone, Debug, Deserialize, Eq, Ord, PartialEq, PartialOrd, Serialize)]
pub struct AccountSubject(String);

impl AccountSubject {
    pub fn parse(value: impl Into<String>) -> Result<Self, ApplyError> {
        let value = value.into();
        valid_identifier(&value, MAX_IDENTIFIER_BYTES)
            .then_some(Self(value))
            .ok_or(ApplyError::Identifier)
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

#[derive(Clone, Debug, Deserialize, Eq, Ord, PartialEq, PartialOrd, Serialize)]
pub struct TransactionId(String);

impl TransactionId {
    pub fn parse(value: impl Into<String>) -> Result<Self, ApplyError> {
        let value = value.into();
        valid_identifier(&value, MAX_IDENTIFIER_BYTES)
            .then_some(Self(value))
            .ok_or(ApplyError::Identifier)
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, Ord, PartialEq, PartialOrd, Serialize)]
pub struct DeviceThumbprint(pub [u8; 32]);

#[derive(Clone, Copy, Debug, Deserialize, Eq, Ord, PartialEq, PartialOrd, Serialize)]
pub enum Storefront {
    AppGallery,
    AppStore,
    MicrosoftStore,
    ApprovedDirectCheckout,
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, Ord, PartialEq, PartialOrd, Serialize)]
pub enum Offer {
    Supporter6,
    AllDevice66,
}

impl Offer {
    pub fn expected_price_minor(self) -> u32 {
        match self {
            Self::Supporter6 => 600,
            Self::AllDevice66 => 6600,
        }
    }

    fn grant(self) -> EffectiveGrant {
        match self {
            Self::Supporter6 => EffectiveGrant::Supporter,
            Self::AllDevice66 => EffectiveGrant::AllDevice,
        }
    }
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, Ord, PartialEq, PartialOrd, Serialize)]
pub enum EffectiveGrant {
    Supporter,
    AllDevice,
}

impl EffectiveGrant {
    pub fn claim(self) -> &'static str {
        match self {
            Self::Supporter => "supporter",
            Self::AllDevice => "all-device",
        }
    }
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub enum EventDisposition {
    Active,
    Revoked,
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub enum PurchaseSemantics {
    OneTimeEntitlement,
    Subscription,
    Consumable,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct VerifiedStoreEvent {
    pub(crate) storefront: Storefront,
    pub(crate) transaction_id: TransactionId,
    pub(crate) account: AccountSubject,
    pub(crate) offer: Offer,
    pub(crate) currency: String,
    pub(crate) price_minor: u32,
    pub(crate) purchase_semantics: PurchaseSemantics,
    pub(crate) disposition: EventDisposition,
    pub(crate) store_sequence: u64,
    pub(crate) observed_at_unix_seconds: u64,
    pub(crate) authority_receipt_sha256: [u8; 32],
}

impl VerifiedStoreEvent {
    pub fn storefront(&self) -> Storefront {
        self.storefront
    }

    pub fn transaction_id(&self) -> &str {
        self.transaction_id.as_str()
    }

    pub fn account(&self) -> &AccountSubject {
        &self.account
    }

    pub fn offer(&self) -> Offer {
        self.offer
    }

    pub fn currency(&self) -> &str {
        &self.currency
    }

    pub fn price_minor(&self) -> u32 {
        self.price_minor
    }

    pub fn purchase_semantics(&self) -> PurchaseSemantics {
        self.purchase_semantics
    }

    pub fn disposition(&self) -> EventDisposition {
        self.disposition
    }

    pub fn store_sequence(&self) -> u64 {
        self.store_sequence
    }

    pub fn observed_at_unix_seconds(&self) -> u64 {
        self.observed_at_unix_seconds
    }

    pub fn authority_receipt_sha256(&self) -> &[u8; 32] {
        &self.authority_receipt_sha256
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct DeviceEnrollment {
    pub account: AccountSubject,
    pub audience: String,
    pub thumbprint: DeviceThumbprint,
    pub proof_receipt_sha256: [u8; 32],
    pub enrolled_at_unix_seconds: u64,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct ApplyOutcome {
    pub changed: bool,
    pub effective_grant: Option<EffectiveGrant>,
    pub grant_version: u64,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ApplyError {
    Identifier,
    Currency,
    Price,
    PurchaseSemantics,
    Sequence,
    Time,
    AuthorityReceipt,
    TransactionConflict,
    SequenceConflict,
    AccountMissing,
    AccountDeleted,
    DeviceProof,
    DeviceConflict,
    NoActiveGrant,
    VersionExhausted,
}

#[derive(Clone, Debug, Eq, PartialEq)]
struct TransactionState {
    account: AccountSubject,
    offer: Offer,
    purchase_semantics: PurchaseSemantics,
    disposition: EventDisposition,
    sequence: u64,
    observed_at_unix_seconds: u64,
    authority_receipt_sha256: [u8; 32],
}

#[derive(Clone, Debug, Eq, PartialEq)]
struct DeviceState {
    audience: String,
    proof_receipt_sha256: [u8; 32],
    enrolled_at_unix_seconds: u64,
}

#[derive(Default)]
struct AccountState {
    transactions: BTreeSet<(Storefront, TransactionId)>,
    devices: BTreeMap<DeviceThumbprint, DeviceState>,
    effective_grant: Option<EffectiveGrant>,
    grant_version: u64,
    deleted: bool,
    restore_after_session_issued_at: u64,
}

#[derive(Default)]
pub struct LicenseLedger {
    transactions: BTreeMap<(Storefront, TransactionId), TransactionState>,
    accounts: BTreeMap<AccountSubject, AccountState>,
}

impl LicenseLedger {
    pub fn apply_store_event(
        &mut self,
        event: VerifiedStoreEvent,
    ) -> Result<ApplyOutcome, ApplyError> {
        self.apply_store_event_only(event)
    }

    pub fn apply_store_event_for_restore(
        &mut self,
        event: VerifiedStoreEvent,
        session_issued_at_unix_seconds: u64,
    ) -> Result<ApplyOutcome, ApplyError> {
        let account = event.account.clone();
        let active = event.disposition == EventDisposition::Active;
        if active
            && self.accounts.get(&account).is_some_and(|state| {
                state.deleted
                    && session_issued_at_unix_seconds <= state.restore_after_session_issued_at
            })
        {
            return Err(ApplyError::AccountDeleted);
        }
        let outcome = self.apply_store_event_only(event)?;
        let deleted = self
            .accounts
            .get(&account)
            .is_some_and(|state| state.deleted);
        if !deleted || !active {
            return Ok(outcome);
        }
        let state = self
            .accounts
            .get_mut(&account)
            .ok_or(ApplyError::AccountMissing)?;
        state.deleted = false;
        state.restore_after_session_issued_at = 0;
        self.recompute(&account)
    }

    fn apply_store_event_only(
        &mut self,
        event: VerifiedStoreEvent,
    ) -> Result<ApplyOutcome, ApplyError> {
        validate_event(&event)?;
        let key = (event.storefront, event.transaction_id.clone());
        if let Some(existing) = self.transactions.get(&key) {
            if existing.account != event.account
                || existing.offer != event.offer
                || existing.purchase_semantics != event.purchase_semantics
            {
                return Err(ApplyError::TransactionConflict);
            }
            if event.store_sequence < existing.sequence {
                return Err(ApplyError::Sequence);
            }
            if event.store_sequence == existing.sequence {
                if existing.disposition == event.disposition
                    && existing.observed_at_unix_seconds == event.observed_at_unix_seconds
                    && existing.authority_receipt_sha256 == event.authority_receipt_sha256
                {
                    let account = self
                        .accounts
                        .get(&event.account)
                        .ok_or(ApplyError::AccountMissing)?;
                    return Ok(ApplyOutcome {
                        changed: false,
                        effective_grant: account.effective_grant,
                        grant_version: account.grant_version,
                    });
                }
                return Err(ApplyError::SequenceConflict);
            }
            if event.observed_at_unix_seconds < existing.observed_at_unix_seconds {
                return Err(ApplyError::Time);
            }
        }

        self.transactions.insert(
            key.clone(),
            TransactionState {
                account: event.account.clone(),
                offer: event.offer,
                purchase_semantics: event.purchase_semantics,
                disposition: event.disposition,
                sequence: event.store_sequence,
                observed_at_unix_seconds: event.observed_at_unix_seconds,
                authority_receipt_sha256: event.authority_receipt_sha256,
            },
        );
        self.accounts
            .entry(event.account.clone())
            .or_default()
            .transactions
            .insert(key);
        self.recompute(&event.account)
    }

    pub fn delete_account(
        &mut self,
        account: &AccountSubject,
        session_issued_at_unix_seconds: u64,
    ) -> Result<bool, ApplyError> {
        if session_issued_at_unix_seconds == 0 {
            return Err(ApplyError::Time);
        }
        let state = self.accounts.entry(account.clone()).or_default();
        if state.deleted {
            if session_issued_at_unix_seconds <= state.restore_after_session_issued_at {
                return Ok(false);
            }
            state.restore_after_session_issued_at = session_issued_at_unix_seconds;
            return Ok(true);
        }
        state.grant_version = state
            .grant_version
            .checked_add(1)
            .ok_or(ApplyError::VersionExhausted)?;
        state.devices.clear();
        state.effective_grant = None;
        state.deleted = true;
        state.restore_after_session_issued_at = session_issued_at_unix_seconds;
        Ok(true)
    }

    pub fn enroll_device(&mut self, enrollment: DeviceEnrollment) -> Result<bool, ApplyError> {
        if !valid_identifier(&enrollment.audience, 128)
            || enrollment.enrolled_at_unix_seconds == 0
            || all_zero(&enrollment.proof_receipt_sha256)
        {
            return Err(ApplyError::DeviceProof);
        }
        let account = self
            .accounts
            .get_mut(&enrollment.account)
            .ok_or(ApplyError::AccountMissing)?;
        if account.deleted {
            return Err(ApplyError::AccountDeleted);
        }
        let state = DeviceState {
            audience: enrollment.audience,
            proof_receipt_sha256: enrollment.proof_receipt_sha256,
            enrolled_at_unix_seconds: enrollment.enrolled_at_unix_seconds,
        };
        match account.devices.get(&enrollment.thumbprint) {
            Some(existing) if existing == &state => Ok(false),
            Some(_) => Err(ApplyError::DeviceConflict),
            None => {
                account.devices.insert(enrollment.thumbprint, state);
                Ok(true)
            }
        }
    }

    pub fn grant_for_device(
        &self,
        account: &AccountSubject,
        thumbprint: DeviceThumbprint,
    ) -> Result<(EffectiveGrant, u64, &str), ApplyError> {
        let state = self
            .accounts
            .get(account)
            .ok_or(ApplyError::AccountMissing)?;
        if state.deleted {
            return Err(ApplyError::AccountDeleted);
        }
        let grant = state.effective_grant.ok_or(ApplyError::NoActiveGrant)?;
        let device = state
            .devices
            .get(&thumbprint)
            .ok_or(ApplyError::DeviceProof)?;
        Ok((grant, state.grant_version, device.audience.as_str()))
    }

    fn recompute(&mut self, account: &AccountSubject) -> Result<ApplyOutcome, ApplyError> {
        let state = self
            .accounts
            .get(account)
            .ok_or(ApplyError::AccountMissing)?;
        let effective = (!state.deleted)
            .then(|| {
                state
                    .transactions
                    .iter()
                    .filter_map(|key| self.transactions.get(key))
                    .filter(|value| value.disposition == EventDisposition::Active)
                    .map(|value| value.offer.grant())
                    .max()
            })
            .flatten();
        let account = self
            .accounts
            .get_mut(account)
            .ok_or(ApplyError::AccountMissing)?;
        let changed = account.effective_grant != effective;
        if changed {
            account.grant_version = account
                .grant_version
                .checked_add(1)
                .ok_or(ApplyError::VersionExhausted)?;
            account.effective_grant = effective;
        }
        Ok(ApplyOutcome {
            changed,
            effective_grant: account.effective_grant,
            grant_version: account.grant_version,
        })
    }
}

fn validate_event(event: &VerifiedStoreEvent) -> Result<(), ApplyError> {
    if event.currency != "CNY" {
        return Err(ApplyError::Currency);
    }
    if event.price_minor != event.offer.expected_price_minor() {
        return Err(ApplyError::Price);
    }
    if event.purchase_semantics != PurchaseSemantics::OneTimeEntitlement {
        return Err(ApplyError::PurchaseSemantics);
    }
    if event.store_sequence == 0 {
        return Err(ApplyError::Sequence);
    }
    if event.observed_at_unix_seconds == 0 {
        return Err(ApplyError::Time);
    }
    if all_zero(&event.authority_receipt_sha256) {
        return Err(ApplyError::AuthorityReceipt);
    }
    Ok(())
}

fn valid_identifier(value: &str, maximum: usize) -> bool {
    !value.is_empty()
        && value.len() <= maximum
        && value.chars().all(|character| !character.is_control())
}

fn all_zero(value: &[u8]) -> bool {
    value.iter().all(|byte| *byte == 0)
}
