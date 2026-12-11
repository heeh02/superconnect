//! Durable domain transaction coordinator over a compare-and-swap state store.

use super::{LicenseStateStore, StateStoreError, StoredLicenseState};
use crate::api::{
    AuthenticatedAccount, ChallengeMaterial, DeviceChallengeRequest, DeviceChallengeResponse,
    DeviceEnrollmentResponse, DeviceGrantResponse, DeviceProofRequest, LicenseApiError,
    LicenseApplication,
};
use crate::domain::{ApplyOutcome, VerifiedStoreEvent};

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum DurableLicenseError {
    Application(LicenseApiError),
    Store(StateStoreError),
    State,
}

pub struct DurableLicenseApplication<S> {
    application: LicenseApplication,
    store: S,
    revision: u64,
}

impl<S: LicenseStateStore> DurableLicenseApplication<S> {
    pub fn open(
        mut application: LicenseApplication,
        mut store: S,
    ) -> Result<Self, DurableLicenseError> {
        let revision = match store.load().map_err(DurableLicenseError::Store)? {
            Some(stored) => {
                application
                    .restore_state(stored.state())
                    .map_err(|_| DurableLicenseError::State)?;
                let normalized = application
                    .encode_state()
                    .map_err(|_| DurableLicenseError::State)?;
                if normalized == stored.state() {
                    stored.revision()
                } else {
                    store
                        .compare_and_swap(stored.revision(), &normalized)
                        .map_err(DurableLicenseError::Store)?
                }
            }
            None => 0,
        };
        Ok(Self {
            application,
            store,
            revision,
        })
    }

    pub fn revision(&self) -> u64 {
        self.revision
    }

    pub fn verification_key_sec1(&self) -> Vec<u8> {
        self.application.verification_key_sec1()
    }

    pub fn snapshot_for_backup(&self) -> Result<StoredLicenseState, DurableLicenseError> {
        if self.revision == 0 {
            return Err(DurableLicenseError::State);
        }
        let state = self
            .application
            .encode_state()
            .map_err(|_| DurableLicenseError::State)?;
        StoredLicenseState::new(self.revision, state).map_err(DurableLicenseError::Store)
    }

    pub fn apply_verified_store_event(
        &mut self,
        event: VerifiedStoreEvent,
    ) -> Result<ApplyOutcome, DurableLicenseError> {
        self.transact(|application| application.apply_verified_store_event(event))
    }

    pub fn apply_verified_store_event_for_restore(
        &mut self,
        principal: &AuthenticatedAccount,
        event: VerifiedStoreEvent,
    ) -> Result<ApplyOutcome, DurableLicenseError> {
        self.transact(|application| {
            application.apply_verified_store_event_for_restore(principal, event)
        })
    }

    pub fn delete_account(
        &mut self,
        principal: &AuthenticatedAccount,
    ) -> Result<bool, DurableLicenseError> {
        let before = self
            .application
            .encode_state()
            .map_err(|_| DurableLicenseError::State)?;
        let changed = self
            .application
            .delete_account(principal)
            .map_err(DurableLicenseError::Application)?;
        if changed {
            self.commit_or_restore(&before)?;
        }
        Ok(changed)
    }

    pub fn begin_device_proof(
        &mut self,
        principal: &AuthenticatedAccount,
        request: DeviceChallengeRequest,
        material: ChallengeMaterial,
        now_unix_seconds: u64,
    ) -> Result<DeviceChallengeResponse, DurableLicenseError> {
        self.transact(|application| {
            application.begin_device_proof(principal, request, material, now_unix_seconds)
        })
    }

    pub fn enroll_device(
        &mut self,
        principal: &AuthenticatedAccount,
        request: DeviceProofRequest,
        now_unix_seconds: u64,
    ) -> Result<DeviceEnrollmentResponse, DurableLicenseError> {
        self.transact_consuming_application_error(|application| {
            application.enroll_device(principal, request, now_unix_seconds)
        })
    }

    pub fn refresh_grant(
        &mut self,
        principal: &AuthenticatedAccount,
        request: DeviceProofRequest,
        now_unix_seconds: u64,
        token_id: &str,
    ) -> Result<DeviceGrantResponse, DurableLicenseError> {
        self.transact_consuming_application_error(|application| {
            application.refresh_grant(principal, request, now_unix_seconds, token_id)
        })
    }

    fn transact<T>(
        &mut self,
        operation: impl FnOnce(&mut LicenseApplication) -> Result<T, LicenseApiError>,
    ) -> Result<T, DurableLicenseError> {
        let before = self
            .application
            .encode_state()
            .map_err(|_| DurableLicenseError::State)?;
        let result = match operation(&mut self.application) {
            Ok(value) => value,
            Err(error) => {
                self.application
                    .restore_state(&before)
                    .map_err(|_| DurableLicenseError::State)?;
                return Err(DurableLicenseError::Application(error));
            }
        };
        self.commit_or_restore(&before)?;
        Ok(result)
    }

    fn transact_consuming_application_error<T>(
        &mut self,
        operation: impl FnOnce(&mut LicenseApplication) -> Result<T, LicenseApiError>,
    ) -> Result<T, DurableLicenseError> {
        let before = self
            .application
            .encode_state()
            .map_err(|_| DurableLicenseError::State)?;
        match operation(&mut self.application) {
            Ok(result) => {
                self.commit_or_restore(&before)?;
                Ok(result)
            }
            Err(application_error) => {
                let after = self.encode_after_or_restore(&before)?;
                if after != before {
                    self.commit_bytes_or_restore(&before, &after)?;
                }
                Err(DurableLicenseError::Application(application_error))
            }
        }
    }

    fn commit_or_restore(&mut self, before: &[u8]) -> Result<(), DurableLicenseError> {
        let after = self.encode_after_or_restore(before)?;
        self.commit_bytes_or_restore(before, &after)
    }

    fn encode_after_or_restore(&mut self, before: &[u8]) -> Result<Vec<u8>, DurableLicenseError> {
        match self.application.encode_state() {
            Ok(after) => Ok(after),
            Err(()) => {
                self.application
                    .restore_state(before)
                    .map_err(|_| DurableLicenseError::State)?;
                Err(DurableLicenseError::State)
            }
        }
    }

    fn commit_bytes_or_restore(
        &mut self,
        before: &[u8],
        after: &[u8],
    ) -> Result<(), DurableLicenseError> {
        match self.store.compare_and_swap(self.revision, after) {
            Ok(revision) => {
                self.revision = revision;
                Ok(())
            }
            Err(error) => {
                self.application
                    .restore_state(before)
                    .map_err(|_| DurableLicenseError::State)?;
                Err(DurableLicenseError::Store(error))
            }
        }
    }
}
