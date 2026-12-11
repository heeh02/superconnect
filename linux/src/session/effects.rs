use std::collections::VecDeque;
use std::io;

use super::driver::SessionDriver;
use super::types::{DriverError, Role, UiEvent};
use superconnect_core::secure_connection::{
    SecureConnectionEffect, SecureConnectionEffects, SecureConnectionEvent,
};
use superconnect_core::session::{SessionEffect, SessionEvent, SessionFatalReason};

impl SessionDriver {
    pub(super) fn dispatch_session<W>(&mut self, event: SessionEvent, write: &mut W)
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        let effects = self.connection.apply(SecureConnectionEvent::Session(event));
        self.execute_effects(effects, write);
    }

    pub(super) fn execute_effects<W>(&mut self, effects: SecureConnectionEffects, write: &mut W)
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        let mut pending = VecDeque::new();
        self.execute_batch(effects, write, &mut pending);
        while let Some(event) = pending.pop_front() {
            let next = self.connection.apply(event);
            self.execute_batch(next, write, &mut pending);
        }
    }

    fn execute_batch<W>(
        &mut self,
        effects: SecureConnectionEffects,
        write: &mut W,
        pending: &mut VecDeque<SecureConnectionEvent>,
    ) where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        for effect in effects.iter().copied() {
            match effect {
                SecureConnectionEffect::Session(value) => {
                    self.execute_session_effect(value, write, pending);
                }
                SecureConnectionEffect::PrepareRecordContext {
                    generation,
                    operation,
                } => {
                    let material = self.make_record_material();
                    pending.push_back(SecureConnectionEvent::RecordMaterialPrepared {
                        generation,
                        operation,
                        material,
                    });
                }
                SecureConnectionEffect::ActivateRecords {
                    generation,
                    operation,
                } => {
                    // This driver is the only transport owner, so its Rust Record route is active.
                    pending.push_back(SecureConnectionEvent::RecordsActivated {
                        generation,
                        operation,
                        success: true,
                    });
                }
                SecureConnectionEffect::DisposeRecords { .. } => self.wipe_connection_artifacts(),
            }
        }
    }

    fn execute_session_effect<W>(
        &mut self,
        effect: SessionEffect,
        write: &mut W,
        pending: &mut VecDeque<SecureConnectionEvent>,
    ) where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        match effect {
            SessionEffect::OpenTransport { operation } => {
                // start() is allowed only after the native transport actually opened.
                pending.push_back(SecureConnectionEvent::Session(
                    SessionEvent::TransportOpened {
                        generation: self.config.generation,
                        operation,
                    },
                ));
            }
            SessionEffect::ArmHandshakeTimer { token } => {
                let timeout_ms = match self.config.role {
                    Role::Source => superconnect_core::admission::PAIRING_TIMEOUT_MS,
                    Role::Receiver => superconnect_core::admission::AUTHENTICATION_TIMEOUT_MS,
                };
                self.arm_handshake_timer(token, timeout_ms);
            }
            SessionEffect::CancelHandshakeTimer { token } => {
                if self.current_handshake_timer == Some(token) {
                    self.current_handshake_timer = None;
                }
                self.events.push(UiEvent::CancelHandshakeTimer {
                    generation: self.config.generation,
                    token,
                });
            }
            SessionEffect::SendHello { generation, .. } => {
                if generation != self.config.generation || !self.send_hello(write) {
                    self.fail_core(pending, DriverError::TransportWrite);
                }
            }
            SessionEffect::SendHelloAck { .. }
            | SessionEffect::SendEnrollment { .. }
            | SessionEffect::SendAuth { .. }
            | SessionEffect::SubmitFinalAuthAck { .. }
            | SessionEffect::SubmitFinalHelloAck { .. } => {
                self.execute_wire_effect(effect, write, pending);
            }
            SessionEffect::LoadCredential { .. }
            | SessionEffect::OpenEnrollment { .. }
            | SessionEffect::RequestEnrollmentApproval { .. }
            | SessionEffect::PrepareEnrollment { .. }
            | SessionEffect::GenerateChallenge { .. }
            | SessionEffect::CreateAuthProof { .. }
            | SessionEffect::VerifyPeerProof { .. }
            | SessionEffect::ClaimAdmission { .. }
            | SessionEffect::CreateMutualProof { .. }
            | SessionEffect::VerifyMutualProof { .. }
            | SessionEffect::WriteCredential { .. }
            | SessionEffect::CancelCredentialWrite { .. } => {
                self.execute_auth_effect(effect, write, pending);
            }
            SessionEffect::CommitCapabilities {
                operation,
                peer,
                media_role,
            } => {
                self.begin_capabilities(operation, peer, media_role, write, pending);
            }
            SessionEffect::NotifyReady => {
                if let Some(peer) = self.peer.as_ref() {
                    self.events.push(UiEvent::Ready {
                        peer_id: peer.peer_id.clone(),
                    });
                } else {
                    self.fail_core(pending, DriverError::CoreRejected);
                }
            }
            SessionEffect::NotifyStreaming => self.events.push(UiEvent::Streaming),
            SessionEffect::CloseTransport => {
                self.close_requested = true;
                if self.admission_accepted {
                    self.release_admission();
                }
                self.events.push(UiEvent::CloseTransport);
            }
            SessionEffect::NotifyClosed => {
                self.terminal = true;
                self.wipe_connection_artifacts();
                self.events.push(UiEvent::Closed);
            }
            SessionEffect::ReleaseAdmission { claim } => {
                if claim.get() == self.owner.get() {
                    self.release_admission();
                }
            }
            SessionEffect::NotifyFatal(reason) => {
                self.terminal = true;
                self.wipe_connection_artifacts();
                self.try_send_fatal(reason, write);
                self.events.push(UiEvent::Fatal(reason));
            }
        }
    }

    pub(super) fn fail_core(
        &mut self,
        pending: &mut VecDeque<SecureConnectionEvent>,
        error: DriverError,
    ) {
        self.report_error(error);
        pending.push_back(SecureConnectionEvent::Session(
            SessionEvent::TransportFailed {
                generation: self.config.generation,
            },
        ));
    }

    pub(super) fn try_send_fatal<W>(&mut self, reason: SessionFatalReason, write: &mut W)
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        if let Ok(json) = superconnect_core::encode_control_session_fatal_error_wire_v1(reason) {
            let _ = self.write_control(json.as_bytes(), write);
        }
    }
}
