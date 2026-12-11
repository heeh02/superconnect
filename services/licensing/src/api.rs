use crate::domain::{
    AccountSubject, ApplyError, ApplyOutcome, DeviceThumbprint, LicenseLedger,
    LicenseLedgerSnapshot, VerifiedStoreEvent,
};
use crate::issuer::LicenseIssuer;
use crate::proof::{
    BeginDeviceProofChallenge, DeviceGrantExchange, DeviceGrantExchangeSnapshot,
    DeviceProofChallenge, DeviceProofOperation, DeviceProofSubmission, ProofError,
};
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use serde::{Deserialize, Serialize};

mod store_reference;
pub(crate) use store_reference::StoreReferenceResponse;
pub use store_reference::{
    StoreEventGateway, StoreGatewayError, StoreReferenceRequest, StoreReferenceView,
};

const CONTRACT: &str = "SC-LICENSE-HTTP-v1";
const MAX_CHALLENGE_REQUEST_BYTES: usize = 1024;
const MAX_PROOF_REQUEST_BYTES: usize = 4096;
const MAX_ACCOUNT_DELETION_REQUEST_BYTES: usize = 64;
const MAX_CHALLENGE_ID_BYTES: usize = 128;
const MAX_AUDIENCE_BYTES: usize = 128;
const MAX_CHALLENGE_LIFETIME_SECONDS: u64 = 5 * 60;
const STATE_CONTRACT: &str = "SC-LICENSE-STATE-v1";

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct LicenseApplicationState {
    contract: String,
    ledger: LicenseLedgerSnapshot,
    proofs: DeviceGrantExchangeSnapshot,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct AuthenticatedAccount {
    subject: AccountSubject,
    session_issued_at_unix_seconds: u64,
}

impl AuthenticatedAccount {
    /// Construct only after an account adapter has authenticated the external session.
    pub fn from_verified_subject(
        subject: AccountSubject,
        session_issued_at_unix_seconds: u64,
    ) -> Self {
        Self {
            subject,
            session_issued_at_unix_seconds,
        }
    }

    pub fn subject(&self) -> &AccountSubject {
        &self.subject
    }

    pub fn session_issued_at_unix_seconds(&self) -> u64 {
        self.session_issued_at_unix_seconds
    }
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct AccountDeletionRequest {
    confirm: bool,
}

impl AccountDeletionRequest {
    pub fn decode(bytes: &[u8]) -> Result<Self, LicenseApiError> {
        if bytes.is_empty() || bytes.len() > MAX_ACCOUNT_DELETION_REQUEST_BYTES {
            return Err(LicenseApiError::Input);
        }
        let request: Self = serde_json::from_slice(bytes).map_err(|_| LicenseApiError::Input)?;
        request
            .confirm
            .then_some(request)
            .ok_or(LicenseApiError::Input)
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ChallengeMaterial {
    id: String,
    nonce: [u8; 32],
}

impl ChallengeMaterial {
    pub fn new(id: impl Into<String>, nonce: [u8; 32]) -> Result<Self, LicenseApiError> {
        let id = id.into();
        if !valid_identifier(&id, MAX_CHALLENGE_ID_BYTES) {
            return Err(LicenseApiError::Input);
        }
        if nonce.iter().all(|byte| *byte == 0) {
            return Err(LicenseApiError::Input);
        }
        Ok(Self { id, nonce })
    }

    pub fn id(&self) -> &str {
        &self.id
    }

    pub fn nonce(&self) -> &[u8; 32] {
        &self.nonce
    }
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
enum WireOperation {
    Enroll,
    Refresh,
}

impl From<WireOperation> for DeviceProofOperation {
    fn from(value: WireOperation) -> Self {
        match value {
            WireOperation::Enroll => Self::Enroll,
            WireOperation::Refresh => Self::Refresh,
        }
    }
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct DeviceChallengeRequest {
    operation: WireOperation,
    audience: String,
}

impl DeviceChallengeRequest {
    pub fn decode(bytes: &[u8]) -> Result<Self, LicenseApiError> {
        if bytes.is_empty() || bytes.len() > MAX_CHALLENGE_REQUEST_BYTES {
            return Err(LicenseApiError::Input);
        }
        let request: Self = serde_json::from_slice(bytes).map_err(|_| LicenseApiError::Input)?;
        if !valid_identifier(&request.audience, MAX_AUDIENCE_BYTES) {
            return Err(LicenseApiError::Input);
        }
        Ok(request)
    }
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct WireDeviceProofRequest {
    challenge_id: String,
    #[serde(rename = "publicKeySEC1Base64URL")]
    public_key_sec1_base64_url: String,
    #[serde(rename = "signatureDERBase64URL")]
    signature_der_base64_url: String,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct DeviceProofRequest(DeviceProofSubmission);

impl DeviceProofRequest {
    pub fn decode(bytes: &[u8]) -> Result<Self, LicenseApiError> {
        if bytes.is_empty() || bytes.len() > MAX_PROOF_REQUEST_BYTES {
            return Err(LicenseApiError::Input);
        }
        let request: WireDeviceProofRequest =
            serde_json::from_slice(bytes).map_err(|_| LicenseApiError::Input)?;
        Self::from_submission(
            request.challenge_id,
            decode_base64url(&request.public_key_sec1_base64_url, 65)?,
            decode_base64url(&request.signature_der_base64_url, 80)?,
        )
    }

    pub fn from_submission(
        challenge_id: impl Into<String>,
        public_key_sec1: Vec<u8>,
        signature_der: Vec<u8>,
    ) -> Result<Self, LicenseApiError> {
        let challenge_id = challenge_id.into();
        if !valid_identifier(&challenge_id, MAX_CHALLENGE_ID_BYTES)
            || public_key_sec1.len() != 65
            || public_key_sec1.first() != Some(&0x04)
            || signature_der.is_empty()
            || signature_der.len() > 80
        {
            return Err(LicenseApiError::Input);
        }
        Ok(Self(DeviceProofSubmission {
            challenge_id,
            public_key_sec1,
            signature_der,
        }))
    }

    fn into_submission(self) -> DeviceProofSubmission {
        self.0
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct DeviceChallengeResponse {
    challenge: DeviceProofChallenge,
    authenticated_server_time_unix_seconds: u64,
}

impl DeviceChallengeResponse {
    pub fn challenge(&self) -> &DeviceProofChallenge {
        &self.challenge
    }

    pub fn encode_json(&self) -> Result<Vec<u8>, LicenseApiError> {
        #[derive(Serialize)]
        #[serde(rename_all = "camelCase")]
        struct Response<'a> {
            contract: &'static str,
            operation: WireOperation,
            audience: &'a str,
            challenge_id: &'a str,
            #[serde(rename = "nonceBase64URL")]
            nonce_base64_url: String,
            expires_at_unix_seconds: u64,
            authenticated_server_time_unix_seconds: u64,
        }
        serde_json::to_vec(&Response {
            contract: CONTRACT,
            operation: match self.challenge.operation {
                DeviceProofOperation::Enroll => WireOperation::Enroll,
                DeviceProofOperation::Refresh => WireOperation::Refresh,
            },
            audience: &self.challenge.audience,
            challenge_id: &self.challenge.id,
            nonce_base64_url: URL_SAFE_NO_PAD.encode(self.challenge.nonce),
            expires_at_unix_seconds: self.challenge.expires_at_unix_seconds,
            authenticated_server_time_unix_seconds: self.authenticated_server_time_unix_seconds,
        })
        .map_err(|_| LicenseApiError::Serialization)
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct DeviceEnrollmentResponse {
    device_thumbprint: DeviceThumbprint,
    changed: bool,
    authenticated_server_time_unix_seconds: u64,
}

impl DeviceEnrollmentResponse {
    pub fn device_thumbprint(&self) -> &[u8; 32] {
        &self.device_thumbprint.0
    }

    pub fn changed(&self) -> bool {
        self.changed
    }

    pub fn encode_json(&self) -> Result<Vec<u8>, LicenseApiError> {
        #[derive(Serialize)]
        #[serde(rename_all = "camelCase")]
        struct Response {
            contract: &'static str,
            #[serde(rename = "deviceKeyThumbprintBase64URL")]
            device_key_thumbprint_base64_url: String,
            changed: bool,
            authenticated_server_time_unix_seconds: u64,
        }
        serde_json::to_vec(&Response {
            contract: CONTRACT,
            device_key_thumbprint_base64_url: URL_SAFE_NO_PAD.encode(self.device_thumbprint.0),
            changed: self.changed,
            authenticated_server_time_unix_seconds: self.authenticated_server_time_unix_seconds,
        })
        .map_err(|_| LicenseApiError::Serialization)
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct DeviceGrantResponse {
    token: String,
    authenticated_server_time_unix_seconds: u64,
}

impl DeviceGrantResponse {
    pub fn token(&self) -> &str {
        &self.token
    }

    pub fn authenticated_server_time_unix_seconds(&self) -> u64 {
        self.authenticated_server_time_unix_seconds
    }

    pub fn encode_json(&self) -> Result<Vec<u8>, LicenseApiError> {
        #[derive(Serialize)]
        #[serde(rename_all = "camelCase")]
        struct Response<'a> {
            contract: &'static str,
            token: &'a str,
            authenticated_server_time_unix_seconds: u64,
        }
        serde_json::to_vec(&Response {
            contract: CONTRACT,
            token: &self.token,
            authenticated_server_time_unix_seconds: self.authenticated_server_time_unix_seconds,
        })
        .map_err(|_| LicenseApiError::Serialization)
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum LicenseApiError {
    Input,
    Time,
    Serialization,
    Domain(ApplyError),
    Proof(ProofError),
}

pub struct LicenseApplication {
    ledger: LicenseLedger,
    proofs: DeviceGrantExchange,
    issuer: LicenseIssuer,
    challenge_lifetime_seconds: u64,
}

impl LicenseApplication {
    pub(crate) fn encode_state(&self) -> Result<Vec<u8>, ()> {
        serde_json::to_vec(&LicenseApplicationState {
            contract: STATE_CONTRACT.to_owned(),
            ledger: self.ledger.snapshot(),
            proofs: self.proofs.snapshot(),
        })
        .map_err(|_| ())
    }

    pub(crate) fn restore_state(&mut self, bytes: &[u8]) -> Result<(), ()> {
        let state: LicenseApplicationState = serde_json::from_slice(bytes).map_err(|_| ())?;
        if state.contract != STATE_CONTRACT {
            return Err(());
        }
        let ledger = LicenseLedger::from_snapshot(state.ledger)?;
        self.proofs.restore_pending(state.proofs)?;
        self.ledger = ledger;
        Ok(())
    }

    pub fn new(
        issuer: LicenseIssuer,
        allowed_audiences: impl IntoIterator<Item = String>,
        challenge_lifetime_seconds: u64,
    ) -> Result<Self, LicenseApiError> {
        if !(1..=MAX_CHALLENGE_LIFETIME_SECONDS).contains(&challenge_lifetime_seconds) {
            return Err(LicenseApiError::Time);
        }
        Ok(Self {
            ledger: LicenseLedger::default(),
            proofs: DeviceGrantExchange::new(allowed_audiences).map_err(LicenseApiError::Proof)?,
            issuer,
            challenge_lifetime_seconds,
        })
    }

    pub fn verification_key_sec1(&self) -> Vec<u8> {
        self.issuer.public_key_sec1()
    }

    /// Input must already be verified by a Store-server adapter.
    pub fn apply_verified_store_event(
        &mut self,
        event: VerifiedStoreEvent,
    ) -> Result<ApplyOutcome, LicenseApiError> {
        self.ledger
            .apply_store_event(event)
            .map_err(LicenseApiError::Domain)
    }

    /// Input must already be verified by a Store-server adapter and explicitly requested by the
    /// authenticated account. This is the only path that may restore a deleted commercial account.
    pub fn apply_verified_store_event_for_restore(
        &mut self,
        principal: &AuthenticatedAccount,
        event: VerifiedStoreEvent,
    ) -> Result<ApplyOutcome, LicenseApiError> {
        if event.account != *principal.subject() || principal.session_issued_at_unix_seconds() == 0
        {
            return Err(LicenseApiError::Input);
        }
        self.ledger
            .apply_store_event_for_restore(event, principal.session_issued_at_unix_seconds())
            .map_err(LicenseApiError::Domain)
    }

    pub fn delete_account(
        &mut self,
        principal: &AuthenticatedAccount,
    ) -> Result<bool, LicenseApiError> {
        let ledger_changed = self
            .ledger
            .delete_account(
                principal.subject(),
                principal.session_issued_at_unix_seconds(),
            )
            .map_err(LicenseApiError::Domain)?;
        let proof_changed = self.proofs.delete_account(principal.subject());
        Ok(ledger_changed || proof_changed)
    }

    pub fn begin_device_proof(
        &mut self,
        principal: &AuthenticatedAccount,
        request: DeviceChallengeRequest,
        material: ChallengeMaterial,
        now_unix_seconds: u64,
    ) -> Result<DeviceChallengeResponse, LicenseApiError> {
        let expires_at = now_unix_seconds
            .checked_add(self.challenge_lifetime_seconds)
            .ok_or(LicenseApiError::Time)?;
        let challenge = self
            .proofs
            .begin(BeginDeviceProofChallenge {
                account: principal.subject().clone(),
                operation: request.operation.into(),
                audience: request.audience,
                challenge_id: material.id,
                nonce: material.nonce,
                now_unix_seconds,
                expires_at_unix_seconds: expires_at,
            })
            .map_err(LicenseApiError::Proof)?;
        Ok(DeviceChallengeResponse {
            challenge,
            authenticated_server_time_unix_seconds: now_unix_seconds,
        })
    }

    pub fn enroll_device(
        &mut self,
        principal: &AuthenticatedAccount,
        request: DeviceProofRequest,
        now_unix_seconds: u64,
    ) -> Result<DeviceEnrollmentResponse, LicenseApiError> {
        let (device_thumbprint, changed) = self
            .proofs
            .enroll(
                &mut self.ledger,
                principal.subject(),
                request.into_submission(),
                now_unix_seconds,
            )
            .map_err(LicenseApiError::Proof)?;
        Ok(DeviceEnrollmentResponse {
            device_thumbprint,
            changed,
            authenticated_server_time_unix_seconds: now_unix_seconds,
        })
    }

    pub fn refresh_grant(
        &mut self,
        principal: &AuthenticatedAccount,
        request: DeviceProofRequest,
        now_unix_seconds: u64,
        token_id: &str,
    ) -> Result<DeviceGrantResponse, LicenseApiError> {
        let envelope = self
            .proofs
            .refresh(
                &self.ledger,
                &self.issuer,
                principal.subject(),
                request.into_submission(),
                now_unix_seconds,
                token_id,
            )
            .map_err(LicenseApiError::Proof)?;
        Ok(DeviceGrantResponse {
            token: envelope.token,
            authenticated_server_time_unix_seconds: envelope.authenticated_server_time_unix_seconds,
        })
    }
}

fn decode_base64url(value: &str, maximum: usize) -> Result<Vec<u8>, LicenseApiError> {
    if value.is_empty() || value.contains('=') || value.len() > maximum.saturating_mul(2) {
        return Err(LicenseApiError::Input);
    }
    let decoded = URL_SAFE_NO_PAD
        .decode(value)
        .map_err(|_| LicenseApiError::Input)?;
    if decoded.is_empty() || decoded.len() > maximum || URL_SAFE_NO_PAD.encode(&decoded) != value {
        return Err(LicenseApiError::Input);
    }
    Ok(decoded)
}

fn valid_identifier(value: &str, maximum: usize) -> bool {
    !value.is_empty()
        && value.len() <= maximum
        && value.chars().all(|character| !character.is_control())
}
