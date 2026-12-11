use super::*;

#[derive(Deserialize, Serialize)]
pub(crate) struct LicenseLedgerSnapshot {
    transactions: Vec<TransactionSnapshot>,
    accounts: Vec<AccountSnapshot>,
}

#[derive(Deserialize, Serialize)]
struct TransactionSnapshot {
    storefront: Storefront,
    transaction_id: TransactionId,
    account: AccountSubject,
    offer: Offer,
    purchase_semantics: PurchaseSemantics,
    disposition: EventDisposition,
    sequence: u64,
    observed_at_unix_seconds: u64,
    authority_receipt_sha256: [u8; 32],
}

#[derive(Deserialize, Serialize)]
struct AccountSnapshot {
    account: AccountSubject,
    devices: Vec<DeviceSnapshot>,
    effective_grant: Option<EffectiveGrant>,
    grant_version: u64,
    #[serde(default)]
    deleted: bool,
    #[serde(default)]
    restore_after_session_issued_at: u64,
}

#[derive(Deserialize, Serialize)]
struct DeviceSnapshot {
    thumbprint: DeviceThumbprint,
    audience: String,
    proof_receipt_sha256: [u8; 32],
    enrolled_at_unix_seconds: u64,
}

impl LicenseLedger {
    pub(crate) fn snapshot(&self) -> LicenseLedgerSnapshot {
        LicenseLedgerSnapshot {
            transactions: self
                .transactions
                .iter()
                .map(
                    |((storefront, transaction_id), state)| TransactionSnapshot {
                        storefront: *storefront,
                        transaction_id: transaction_id.clone(),
                        account: state.account.clone(),
                        offer: state.offer,
                        purchase_semantics: state.purchase_semantics,
                        disposition: state.disposition,
                        sequence: state.sequence,
                        observed_at_unix_seconds: state.observed_at_unix_seconds,
                        authority_receipt_sha256: state.authority_receipt_sha256,
                    },
                )
                .collect(),
            accounts: self
                .accounts
                .iter()
                .map(|(account, state)| AccountSnapshot {
                    account: account.clone(),
                    devices: state
                        .devices
                        .iter()
                        .map(|(thumbprint, device)| DeviceSnapshot {
                            thumbprint: *thumbprint,
                            audience: device.audience.clone(),
                            proof_receipt_sha256: device.proof_receipt_sha256,
                            enrolled_at_unix_seconds: device.enrolled_at_unix_seconds,
                        })
                        .collect(),
                    effective_grant: state.effective_grant,
                    grant_version: state.grant_version,
                    deleted: state.deleted,
                    restore_after_session_issued_at: state.restore_after_session_issued_at,
                })
                .collect(),
        }
    }

    pub(crate) fn from_snapshot(snapshot: LicenseLedgerSnapshot) -> Result<Self, ()> {
        let mut ledger = Self::default();
        for transaction in snapshot.transactions {
            if !valid_identifier(transaction.account.as_str(), MAX_IDENTIFIER_BYTES)
                || !valid_identifier(transaction.transaction_id.as_str(), MAX_IDENTIFIER_BYTES)
            {
                return Err(());
            }
            let event = VerifiedStoreEvent {
                storefront: transaction.storefront,
                transaction_id: transaction.transaction_id.clone(),
                account: transaction.account.clone(),
                offer: transaction.offer,
                currency: "CNY".to_owned(),
                price_minor: transaction.offer.expected_price_minor(),
                purchase_semantics: transaction.purchase_semantics,
                disposition: transaction.disposition,
                store_sequence: transaction.sequence,
                observed_at_unix_seconds: transaction.observed_at_unix_seconds,
                authority_receipt_sha256: transaction.authority_receipt_sha256,
            };
            validate_event(&event).map_err(|_| ())?;
            let key = (transaction.storefront, transaction.transaction_id);
            if ledger
                .transactions
                .insert(
                    key,
                    TransactionState {
                        account: transaction.account,
                        offer: transaction.offer,
                        purchase_semantics: transaction.purchase_semantics,
                        disposition: transaction.disposition,
                        sequence: transaction.sequence,
                        observed_at_unix_seconds: transaction.observed_at_unix_seconds,
                        authority_receipt_sha256: transaction.authority_receipt_sha256,
                    },
                )
                .is_some()
            {
                return Err(());
            }
        }
        for account in snapshot.accounts {
            if !valid_identifier(account.account.as_str(), MAX_IDENTIFIER_BYTES) {
                return Err(());
            }
            let transactions: BTreeSet<_> = ledger
                .transactions
                .iter()
                .filter(|(_, state)| state.account == account.account)
                .map(|(key, _)| key.clone())
                .collect();
            if transactions.is_empty() && !account.deleted {
                return Err(());
            }
            let effective = transactions
                .iter()
                .filter_map(|key| ledger.transactions.get(key))
                .filter(|state| state.disposition == EventDisposition::Active)
                .map(|state| state.offer.grant())
                .max();
            if (account.deleted
                && (!account.devices.is_empty()
                    || account.effective_grant.is_some()
                    || account.grant_version == 0
                    || account.restore_after_session_issued_at == 0))
                || (!account.deleted
                    && (effective != account.effective_grant
                        || (effective.is_some() && account.grant_version == 0)
                        || account.restore_after_session_issued_at != 0))
            {
                return Err(());
            }
            let mut devices = BTreeMap::new();
            for device in account.devices {
                if !valid_identifier(&device.audience, 128)
                    || device.enrolled_at_unix_seconds == 0
                    || all_zero(&device.proof_receipt_sha256)
                    || devices
                        .insert(
                            device.thumbprint,
                            DeviceState {
                                audience: device.audience,
                                proof_receipt_sha256: device.proof_receipt_sha256,
                                enrolled_at_unix_seconds: device.enrolled_at_unix_seconds,
                            },
                        )
                        .is_some()
                {
                    return Err(());
                }
            }
            if ledger
                .accounts
                .insert(
                    account.account,
                    AccountState {
                        transactions,
                        devices,
                        effective_grant: account.effective_grant,
                        grant_version: account.grant_version,
                        deleted: account.deleted,
                        restore_after_session_issued_at: account.restore_after_session_issued_at,
                    },
                )
                .is_some()
            {
                return Err(());
            }
        }
        if ledger
            .transactions
            .values()
            .any(|state| !ledger.accounts.contains_key(&state.account))
        {
            return Err(());
        }
        Ok(ledger)
    }
}
