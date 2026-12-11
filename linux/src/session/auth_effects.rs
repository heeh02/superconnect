use std::collections::VecDeque;
use std::io;
use zeroize::Zeroizing;

use super::driver::SessionDriver;
use super::types::{DriverError, Role};
use crate::credentials::{self, verify_proof};
use superconnect_core::admission::AdmissionEvent;
use superconnect_core::secure_connection::SecureConnectionEvent;
use superconnect_core::session::{
    ArtifactId, BoundedPeerIdentity, CredentialState, SessionEffect, SessionEvent,
};
use superconnect_core::AuthWireMessageV1;

impl SessionDriver {
    pub(super) fn execute_auth_effect<W>(
        &mut self,
        effect: SessionEffect,
        write: &mut W,
        pending: &mut VecDeque<SecureConnectionEvent>,
    ) where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        match effect {
            SessionEffect::LoadCredential { operation, peer } => {
                let peer_id = peer_text(peer);
                if self
                    .peer
                    .as_ref()
                    .is_none_or(|value| value.peer_id != peer_id)
                {
                    self.fail_core(pending, DriverError::CoreRejected);
                    return;
                }
                let (state, valid) = match self.credentials.load(&peer_id) {
                    Ok(Some(secret)) => match self.artifacts.secret(&secret) {
                        Ok(id) => {
                            self.pair_secret = Some(id);
                            (CredentialState::Present(id), true)
                        }
                        Err(()) => (CredentialState::Unavailable, false),
                    },
                    Ok(None) => (CredentialState::Missing, true),
                    Err(_) => (CredentialState::Unavailable, true),
                };
                if !valid {
                    self.report_error(DriverError::ArtifactCapacity);
                }
                pending.push_back(SecureConnectionEvent::Session(
                    SessionEvent::CredentialLoaded {
                        generation: self.config.generation,
                        operation,
                        credential: state,
                    },
                ));
            }
            SessionEffect::OpenEnrollment {
                operation,
                peer,
                peer_enrollment_key,
                ..
            } => {
                let peer_id = peer_text(peer);
                if self.pending_open.is_some()
                    || self
                        .peer
                        .as_ref()
                        .is_none_or(|value| value.peer_id != peer_id)
                    || self.artifacts.peer_key_value(peer_enrollment_key).is_none()
                {
                    self.fail_core(pending, DriverError::CoreRejected);
                } else {
                    // HELLO_ACK and pair_secret are separate Core frames; wait for the latter.
                    self.pending_open = Some((operation.get(), peer_id, peer_enrollment_key));
                }
            }
            SessionEffect::RequestEnrollmentApproval {
                operation, peer, ..
            } => {
                let peer_id = peer_text(peer);
                if self.config.role != Role::Receiver
                    || self
                        .peer
                        .as_ref()
                        .is_none_or(|value| value.peer_id != peer_id)
                {
                    self.fail_core(pending, DriverError::CoreRejected);
                    return;
                }
                self.pending_approval = Some((self.config.generation, operation.get()));
                self.apply_admission_event(
                    AdmissionEvent::PairingPrompt { owner: self.owner },
                    write,
                    pending,
                );
                self.rearm_handshake_for_pairing();
                self.events.push(super::types::UiEvent::PairingRequested {
                    generation: self.config.generation,
                    operation,
                    peer_id,
                    device_name: self
                        .peer
                        .as_ref()
                        .and_then(|value| value.device_name.clone()),
                });
            }
            SessionEffect::PrepareEnrollment {
                operation,
                peer_enrollment_key,
                ..
            } => {
                self.prepare_enrollment(operation, peer_enrollment_key, pending);
            }
            SessionEffect::GenerateChallenge { operation } => {
                match random_nonzero::<32>().and_then(|value| self.add_challenge(&value)) {
                    Ok(id) => {
                        self.responder_challenge = Some(id);
                        pending.push_back(SecureConnectionEvent::Session(
                            SessionEvent::ChallengeGenerated {
                                generation: self.config.generation,
                                operation,
                                challenge: id,
                            },
                        ));
                    }
                    Err(error) => self.fail_core(pending, error),
                }
            }
            SessionEffect::CreateAuthProof {
                operation,
                credential,
                challenge,
            } => {
                self.create_auth_proof(operation, credential, challenge, pending);
            }
            SessionEffect::VerifyPeerProof {
                operation,
                credential,
                challenge,
                proof,
            } => {
                let valid = self.verify_artifact_proof(credential, challenge, proof);
                self.artifacts.remove(proof);
                pending.push_back(SecureConnectionEvent::Session(
                    SessionEvent::PeerProofVerified {
                        generation: self.config.generation,
                        operation,
                        valid,
                    },
                ));
            }
            SessionEffect::ClaimAdmission { operation, .. } => {
                let claimed = self.apply_admission_event(
                    AdmissionEvent::Authenticated { owner: self.owner },
                    write,
                    pending,
                );
                let claim = claimed
                    .then(|| superconnect_core::session::AdmissionClaimId::new(self.owner.get()))
                    .flatten();
                let event = match claim {
                    Some(claim) => SessionEvent::AdmissionClaimSucceeded {
                        generation: self.config.generation,
                        operation,
                        claim,
                    },
                    None => SessionEvent::AdmissionClaimFailed {
                        generation: self.config.generation,
                        operation,
                    },
                };
                pending.push_back(SecureConnectionEvent::Session(event));
            }
            SessionEffect::CreateMutualProof {
                operation,
                credential,
                challenge,
            } => {
                self.create_mutual_proof(operation, credential, challenge, pending);
            }
            SessionEffect::VerifyMutualProof {
                operation,
                credential,
                challenge,
                proof,
            } => {
                let valid = self.verify_artifact_proof(credential, challenge, proof);
                self.artifacts.remove(proof);
                pending.push_back(SecureConnectionEvent::Session(
                    SessionEvent::MutualProofVerified {
                        generation: self.config.generation,
                        operation,
                        valid,
                    },
                ));
            }
            SessionEffect::WriteCredential {
                operation,
                peer,
                credential,
            } => {
                let peer_id = peer_text(peer);
                let success = self
                    .peer
                    .as_ref()
                    .is_some_and(|value| value.peer_id == peer_id)
                    && self
                        .artifacts
                        .secret_value(credential)
                        .is_some_and(|secret| {
                            self.credentials.store_verified(&peer_id, secret).is_ok()
                        });
                pending.push_back(SecureConnectionEvent::Session(
                    SessionEvent::CredentialWriteCompleted {
                        generation: self.config.generation,
                        operation,
                        success,
                    },
                ));
            }
            SessionEffect::CancelCredentialWrite { .. } => {}
            _ => self.fail_core(pending, DriverError::CoreRejected),
        }
    }

    pub(super) fn open_enrollment(
        &mut self,
        message: AuthWireMessageV1,
        pending: &mut VecDeque<SecureConnectionEvent>,
    ) {
        let Some((operation, peer, peer_key)) = self.pending_open.take() else {
            self.fail_core(pending, DriverError::MalformedPeerMessage);
            return;
        };
        if self.peer.as_ref().is_none_or(|value| value.peer_id != peer) {
            self.fail_core(pending, DriverError::CoreRejected);
            return;
        }
        let Some(public_key) = self.artifacts.peer_key_value(peer_key).copied() else {
            self.fail_core(pending, DriverError::CoreRejected);
            return;
        };
        let secret = match self.identity.open_enrollment(&public_key, &message) {
            Ok(value) => value,
            Err(_) => {
                self.fail_core(pending, DriverError::MalformedPeerMessage);
                return;
            }
        };
        match self.artifacts.secret(&secret) {
            Ok(candidate) => {
                self.pair_secret = Some(candidate);
                pending.push_back(SecureConnectionEvent::Session(
                    SessionEvent::EnrollmentOpened {
                        generation: self.config.generation,
                        operation: superconnect_core::session::OperationId::new(operation)
                            .expect("pending enrollment operation is nonzero"),
                        candidate_credential: candidate,
                    },
                ));
            }
            Err(()) => self.fail_core(pending, DriverError::ArtifactCapacity),
        }
    }

    fn prepare_enrollment(
        &mut self,
        operation: superconnect_core::session::OperationId,
        peer_key_id: ArtifactId,
        pending: &mut VecDeque<SecureConnectionEvent>,
    ) {
        if self.config.role != Role::Receiver || self.peer_key != Some(peer_key_id) {
            self.fail_core(pending, DriverError::CoreRejected);
            return;
        }
        let Some(peer_key) = self.artifacts.peer_key_value(peer_key_id).copied() else {
            self.fail_core(pending, DriverError::CoreRejected);
            return;
        };
        let secret = match random_nonzero::<32>() {
            Ok(value) => value,
            Err(error) => {
                self.fail_core(pending, error);
                return;
            }
        };
        let challenge = match random_nonzero::<32>() {
            Ok(value) => value,
            Err(error) => {
                self.fail_core(pending, error);
                return;
            }
        };
        let envelope = match self.identity.seal_enrollment(&peer_key, &secret) {
            Ok(value) => value,
            Err(_) => {
                self.fail_core(pending, DriverError::MalformedPeerMessage);
                return;
            }
        };
        let candidate = match self.artifacts.secret(&secret) {
            Ok(value) => value,
            Err(()) => {
                self.fail_core(pending, DriverError::ArtifactCapacity);
                return;
            }
        };
        let challenge_id = match self.artifacts.challenge(&challenge) {
            Ok(value) => value,
            Err(()) => {
                self.fail_core(pending, DriverError::ArtifactCapacity);
                return;
            }
        };
        let envelope_id = match self.artifacts.envelope(envelope) {
            Ok(value) => value,
            Err(()) => {
                self.fail_core(pending, DriverError::ArtifactCapacity);
                return;
            }
        };
        self.pair_secret = Some(candidate);
        self.responder_challenge = Some(challenge_id);
        pending.push_back(SecureConnectionEvent::Session(
            SessionEvent::EnrollmentPrepared {
                generation: self.config.generation,
                operation,
                candidate_credential: candidate,
                challenge: challenge_id,
                envelope: envelope_id,
            },
        ));
    }

    fn create_auth_proof(
        &mut self,
        operation: superconnect_core::session::OperationId,
        credential: ArtifactId,
        peer_challenge: ArtifactId,
        pending: &mut VecDeque<SecureConnectionEvent>,
    ) {
        let Some(secret) = self.artifacts.secret_value(credential) else {
            self.fail_core(pending, DriverError::CoreRejected);
            return;
        };
        let Some(challenge) = self.artifacts.challenge_value(peer_challenge).copied() else {
            self.fail_core(pending, DriverError::CoreRejected);
            return;
        };
        let Some(peer) = self.peer.as_ref().map(|value| value.peer_id.clone()) else {
            self.fail_core(pending, DriverError::CoreRejected);
            return;
        };
        let proof =
            match credentials::make_proof(secret, self.identity.peer_id(), &peer, &challenge) {
                Ok(value) => Zeroizing::new(value),
                Err(_) => {
                    self.fail_core(pending, DriverError::CoreRejected);
                    return;
                }
            };
        let local_challenge = match random_nonzero::<32>() {
            Ok(value) => value,
            Err(error) => {
                self.fail_core(pending, error);
                return;
            }
        };
        let proof_id = match self.artifacts.proof(&proof) {
            Ok(value) => value,
            Err(()) => {
                self.fail_core(pending, DriverError::ArtifactCapacity);
                return;
            }
        };
        let local_id = match self.artifacts.challenge(&local_challenge) {
            Ok(value) => value,
            Err(()) => {
                self.fail_core(pending, DriverError::ArtifactCapacity);
                return;
            }
        };
        self.initiator_challenge = Some(local_id);
        pending.push_back(SecureConnectionEvent::Session(
            SessionEvent::AuthProofCreated {
                generation: self.config.generation,
                operation,
                proof: proof_id,
                local_challenge: local_id,
            },
        ));
    }

    fn create_mutual_proof(
        &mut self,
        operation: superconnect_core::session::OperationId,
        credential: ArtifactId,
        peer_challenge: ArtifactId,
        pending: &mut VecDeque<SecureConnectionEvent>,
    ) {
        let (Some(secret), Some(challenge), Some(peer)) = (
            self.artifacts.secret_value(credential),
            self.artifacts.challenge_value(peer_challenge).copied(),
            self.peer.as_ref().map(|value| value.peer_id.clone()),
        ) else {
            self.fail_core(pending, DriverError::CoreRejected);
            return;
        };
        let proof =
            match credentials::make_proof(secret, self.identity.peer_id(), &peer, &challenge) {
                Ok(value) => Zeroizing::new(value),
                Err(_) => {
                    self.fail_core(pending, DriverError::CoreRejected);
                    return;
                }
            };
        match self.artifacts.proof(&proof) {
            Ok(proof) => pending.push_back(SecureConnectionEvent::Session(
                SessionEvent::MutualProofCreated {
                    generation: self.config.generation,
                    operation,
                    proof,
                },
            )),
            Err(()) => self.fail_core(pending, DriverError::ArtifactCapacity),
        }
    }

    fn verify_artifact_proof(
        &self,
        credential: ArtifactId,
        challenge: ArtifactId,
        proof: ArtifactId,
    ) -> bool {
        let (Some(secret), Some(nonce), Some(proof), Some(peer)) = (
            self.artifacts.secret_value(credential),
            self.artifacts.challenge_value(challenge),
            self.artifacts.proof_value(proof),
            self.peer.as_ref().map(|value| value.peer_id.as_str()),
        ) else {
            return false;
        };
        verify_proof(proof, secret, peer, self.identity.peer_id(), nonce).unwrap_or(false)
    }

    fn add_challenge(&mut self, value: &[u8; 32]) -> Result<ArtifactId, DriverError> {
        self.artifacts
            .challenge(value)
            .map_err(|_| DriverError::ArtifactCapacity)
    }

    pub(super) fn wipe_connection_artifacts(&mut self) {
        self.artifacts.wipe();
        self.pair_secret = None;
        self.responder_challenge = None;
        self.initiator_challenge = None;
        self.peer_key = None;
        self.pending_open = None;
        self.pending_approval = None;
        self.capabilities = None;
    }

    pub(super) fn make_record_material(
        &self,
    ) -> Option<superconnect_core::secure_connection::SecureRecordMaterial> {
        let secret = self.artifacts.secret_value(self.pair_secret?)?;
        let responder = self.artifacts.challenge_value(self.responder_challenge?)?;
        let initiator = self.artifacts.challenge_value(self.initiator_challenge?)?;
        superconnect_core::secure_connection::SecureRecordMaterial::new(
            *secret, *responder, *initiator,
        )
        .ok()
    }
}

fn peer_text(peer: BoundedPeerIdentity) -> String {
    String::from_utf8_lossy(peer.as_bytes()).into_owned()
}

fn random_nonzero<const N: usize>() -> Result<Zeroizing<[u8; N]>, DriverError> {
    for _ in 0..16 {
        let bytes = credentials::random_bytes::<N>().map_err(|_| DriverError::CoreRejected)?;
        if bytes.iter().any(|byte| *byte != 0) {
            return Ok(bytes);
        }
    }
    Err(DriverError::CoreRejected)
}
