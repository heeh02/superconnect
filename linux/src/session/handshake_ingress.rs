use std::collections::VecDeque;
use std::io;

use super::driver::SessionDriver;
use super::types::{DriverError, PeerInfo, Role, UiEvent};
use superconnect_core::secure_connection::SecureConnectionEvent;
use superconnect_core::session::{
    decode_session_hello_wire_v1, SessionEvent, SessionHelloCapsV1, SessionHelloRoleV1,
    SessionHelloWireKindV1, SessionPhase,
};
use superconnect_core::{
    decode_auth_wire_v1, SC_CONTROL_KIND_AUTH_ACK_V1, SC_CONTROL_KIND_AUTH_V1,
    SC_CONTROL_KIND_PAIR_SECRET_V1,
};

impl SessionDriver {
    pub(super) fn receive_hello<W>(&mut self, bytes: &[u8], write: &mut W)
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        let Ok(hello) = decode_session_hello_wire_v1(bytes) else {
            self.protocol_failure(write);
            return;
        };
        let valid = self.connection.session_phase() == SessionPhase::Hello
            && self.config.role == Role::Receiver
            && hello.kind == SessionHelloWireKindV1::Hello
            && hello.protocol_version == 2
            && hello.auth_version == Some(1)
            && hello.record_version == Some(1)
            && hello.capability_intent_version == Some(2)
            && hello.frame_meta_version == Some(2)
            && hello.desired_role == Some(SessionHelloRoleV1::Source)
            && hello.enrollment_key.is_some()
            && has_h264(&hello.caps);
        if !valid {
            self.protocol_failure(write);
            return;
        }
        let Some(peer) = bounded_peer(&hello.peer_id) else {
            self.protocol_failure(write);
            return;
        };
        let Some(public_key) = hello.enrollment_key else {
            self.protocol_failure(write);
            return;
        };
        if self.peer.is_some() {
            self.protocol_failure(write);
            return;
        }
        let Ok(key_id) = self.artifacts.peer_key(&public_key) else {
            self.report_error(DriverError::ArtifactCapacity);
            self.protocol_failure(write);
            return;
        };
        let info = PeerInfo {
            peer_id: hello.peer_id,
            platform: hello.platform,
            device_name: hello.device_name,
            role: Role::Source,
        };
        self.peer = Some(info.clone());
        self.peer_key = Some(key_id);
        self.events.push(UiEvent::PeerDiscovered(info));
        let version = self
            .connection
            .apply(SecureConnectionEvent::PeerRecordVersion {
                generation: self.config.generation,
                version: hello.record_version,
            });
        self.execute_effects(version, write);
        self.dispatch_session(
            SessionEvent::PeerHello {
                generation: self.config.generation,
                peer,
                auth_version: hello.auth_version,
                peer_enrollment_key: Some(key_id),
            },
            write,
        );
    }

    pub(super) fn receive_hello_ack<W>(&mut self, bytes: &[u8], write: &mut W)
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        let Ok(hello) = decode_session_hello_wire_v1(bytes) else {
            self.protocol_failure(write);
            return;
        };
        let valid = self.connection.session_phase() == SessionPhase::Hello
            && self.config.role == Role::Source
            && hello.kind == SessionHelloWireKindV1::HelloAck
            && hello.protocol_version == 2
            && hello.auth_version == Some(1)
            && hello.record_version == Some(1)
            && hello.capability_intent_version == Some(2)
            && hello.frame_meta_version == Some(2)
            && hello.accepted_role == Some(SessionHelloRoleV1::Receiver)
            && hello.challenge.is_some()
            && hello.needs_pairing.is_some()
            && has_h264(&hello.caps);
        if !valid {
            self.protocol_failure(write);
            return;
        }
        let Some(peer) = bounded_peer(&hello.peer_id) else {
            self.protocol_failure(write);
            return;
        };
        if self.peer.is_some() {
            self.protocol_failure(write);
            return;
        }
        let mut peer_key = None;
        if let Some(key) = hello.enrollment_key {
            match self.artifacts.peer_key(&key) {
                Ok(id) => peer_key = Some(id),
                Err(()) => {
                    self.report_error(DriverError::ArtifactCapacity);
                    self.protocol_failure(write);
                    return;
                }
            }
        }
        let challenge = hello.challenge.expect("validated peer challenge");
        let challenge_id = match self.artifacts.challenge(&challenge) {
            Ok(id) => id,
            Err(()) => {
                self.report_error(DriverError::ArtifactCapacity);
                self.protocol_failure(write);
                return;
            }
        };
        self.responder_challenge = Some(challenge_id);
        self.peer_key = peer_key;
        let info = PeerInfo {
            peer_id: hello.peer_id,
            platform: hello.platform,
            device_name: hello.device_name,
            role: Role::Receiver,
        };
        self.peer = Some(info.clone());
        self.events.push(UiEvent::PeerDiscovered(info));
        let version = self
            .connection
            .apply(SecureConnectionEvent::PeerRecordVersion {
                generation: self.config.generation,
                version: hello.record_version,
            });
        self.execute_effects(version, write);
        self.dispatch_session(
            SessionEvent::PeerHelloAck {
                generation: self.config.generation,
                peer,
                auth_version: hello.auth_version,
                challenge: Some(challenge_id),
                enrollment: hello.needs_pairing == Some(true),
                peer_enrollment_key: peer_key,
            },
            write,
        );
        self.rearm_handshake_for_authentication();
    }

    pub(super) fn receive_auth<W>(&mut self, kind: u32, bytes: &[u8], write: &mut W)
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        let valid_phase = self.connection.session_phase() == SessionPhase::MutualAuth
            || kind == SC_CONTROL_KIND_PAIR_SECRET_V1
                && self.connection.session_phase() == SessionPhase::Enrollment;
        if !valid_phase {
            self.protocol_failure(write);
            return;
        }
        let Ok(message) = decode_auth_wire_v1(bytes) else {
            self.protocol_failure(write);
            return;
        };
        match (kind, message) {
            (
                SC_CONTROL_KIND_AUTH_V1,
                superconnect_core::AuthWireMessageV1::Auth { proof, challenge },
            ) if self.config.role == Role::Receiver => {
                let proof = match self.artifacts.proof(&proof) {
                    Ok(id) => id,
                    Err(()) => {
                        self.report_error(DriverError::ArtifactCapacity);
                        self.protocol_failure(write);
                        return;
                    }
                };
                let challenge = match self.artifacts.challenge(&challenge) {
                    Ok(id) => id,
                    Err(()) => {
                        self.report_error(DriverError::ArtifactCapacity);
                        self.protocol_failure(write);
                        return;
                    }
                };
                self.initiator_challenge = Some(challenge);
                self.dispatch_session(
                    SessionEvent::PeerAuth {
                        generation: self.config.generation,
                        proof,
                        peer_challenge: challenge,
                    },
                    write,
                );
            }
            (
                SC_CONTROL_KIND_AUTH_ACK_V1,
                superconnect_core::AuthWireMessageV1::AuthAck { proof },
            ) if self.config.role == Role::Source => {
                let proof = match self.artifacts.proof(&proof) {
                    Ok(id) => id,
                    Err(()) => {
                        self.report_error(DriverError::ArtifactCapacity);
                        self.protocol_failure(write);
                        return;
                    }
                };
                self.dispatch_session(
                    SessionEvent::PeerAuthAck {
                        generation: self.config.generation,
                        proof,
                    },
                    write,
                );
            }
            (
                SC_CONTROL_KIND_PAIR_SECRET_V1,
                message @ superconnect_core::AuthWireMessageV1::PairSecret { .. },
            ) if self.config.role == Role::Source && self.pending_open.is_some() => {
                let mut pending = VecDeque::new();
                self.open_enrollment(message, &mut pending);
                self.apply_pending(pending, write);
            }
            _ => self.protocol_failure(write),
        }
    }
}

fn bounded_peer(value: &str) -> Option<superconnect_core::session::BoundedPeerIdentity> {
    superconnect_core::session::BoundedPeerIdentity::new(value.as_bytes()).ok()
}

fn has_h264(caps: &Option<SessionHelloCapsV1>) -> bool {
    caps.as_ref()
        .is_some_and(|value| value.codecs & superconnect_core::SC_SESSION_HELLO_CODEC_H264_V1 != 0)
}
