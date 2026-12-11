use std::collections::VecDeque;
use std::io;

use super::driver::SessionDriver;
use super::types::{DriverError, Role};
use superconnect_core::secure_connection::SecureConnectionEvent;
use superconnect_core::session::{
    encode_session_hello_wire_v1, SessionEffect, SessionEvent, SessionHelloCapsV1,
    SessionHelloProjectionV1, SessionHelloRoleV1, SessionHelloWireKindV1, SessionHelloWireV1,
};
use superconnect_core::{encode_auth_wire_v1, AuthWireMessageV1, SC_SESSION_HELLO_CODEC_H264_V1};

impl SessionDriver {
    pub(super) fn send_hello<W>(&mut self, write: &mut W) -> bool
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        if self.config.role != Role::Source {
            return false;
        }
        let wire = self.local_hello(SessionHelloWireKindV1::Hello);
        encode_session_hello_wire_v1(wire)
            .is_ok_and(|json| self.write_control(json.as_bytes(), write))
    }

    pub(super) fn execute_wire_effect<W>(
        &mut self,
        effect: SessionEffect,
        write: &mut W,
        pending: &mut VecDeque<SecureConnectionEvent>,
    ) where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        match effect {
            SessionEffect::SendHelloAck {
                generation,
                media_role,
                auth_version,
                challenge,
                enrollment,
                local_enrollment_key,
                ..
            } => {
                let challenge =
                    challenge.and_then(|id| self.artifacts.challenge_value(id).copied());
                if generation != self.config.generation
                    || self.config.role != Role::Receiver
                    || media_role != superconnect_core::capability::MediaRole::Receiver
                    || auth_version != Some(1)
                    || challenge.is_none()
                    || enrollment != local_enrollment_key.is_some()
                {
                    self.fail_core(pending, DriverError::CoreRejected);
                    return;
                }
                let hello = self.local_hello_ack(challenge, enrollment);
                let success = encode_session_hello_wire_v1(hello)
                    .is_ok_and(|json| self.write_control(json.as_bytes(), write));
                if !success {
                    self.report_error(DriverError::TransportWrite);
                    pending.push_back(SecureConnectionEvent::Session(
                        SessionEvent::TransportFailed {
                            generation: self.config.generation,
                        },
                    ));
                }
            }
            SessionEffect::SendEnrollment { envelope } => {
                let encoded = self
                    .artifacts
                    .envelope_value(envelope)
                    .cloned()
                    .and_then(|message| encode_auth_wire_v1(message).ok());
                let success =
                    encoded.is_some_and(|json| self.write_control(json.as_bytes(), write));
                self.artifacts.remove(envelope);
                if !success {
                    self.report_error(DriverError::TransportWrite);
                    pending.push_back(SecureConnectionEvent::Session(
                        SessionEvent::TransportFailed {
                            generation: self.config.generation,
                        },
                    ));
                }
            }
            SessionEffect::SendAuth { proof, challenge } => {
                let values = self
                    .artifacts
                    .proof_value(proof)
                    .copied()
                    .zip(self.artifacts.challenge_value(challenge).copied());
                let encoded = values.and_then(|(proof, challenge)| {
                    encode_auth_wire_v1(AuthWireMessageV1::Auth { proof, challenge }).ok()
                });
                let success =
                    encoded.is_some_and(|json| self.write_control(json.as_bytes(), write));
                self.artifacts.remove(proof);
                if !success {
                    self.report_error(DriverError::TransportWrite);
                    pending.push_back(SecureConnectionEvent::Session(
                        SessionEvent::TransportFailed {
                            generation: self.config.generation,
                        },
                    ));
                }
            }
            SessionEffect::SubmitFinalAuthAck { operation, proof } => {
                let encoded = self
                    .artifacts
                    .proof_value(proof)
                    .copied()
                    .and_then(|proof| {
                        encode_auth_wire_v1(AuthWireMessageV1::AuthAck { proof }).ok()
                    });
                let success =
                    encoded.is_some_and(|json| self.write_control(json.as_bytes(), write));
                self.artifacts.remove(proof);
                if !success {
                    self.report_error(DriverError::TransportWrite);
                }
                // Core advances only after the synchronous frame write returns.
                pending.push_back(SecureConnectionEvent::Session(
                    SessionEvent::FinalAckSubmitted {
                        generation: self.config.generation,
                        operation,
                        success,
                    },
                ));
            }
            SessionEffect::SubmitFinalHelloAck { .. } => {
                self.fail_core(pending, DriverError::CoreRejected);
            }
            _ => self.fail_core(pending, DriverError::CoreRejected),
        }
    }

    fn local_hello(&self, kind: SessionHelloWireKindV1) -> SessionHelloWireV1 {
        let source = self.config.role == Role::Source;
        SessionHelloWireV1 {
            kind,
            legacy_role: "linux".to_owned(),
            protocol_version: 2,
            auth_version: Some(1),
            record_version: Some(1),
            capability_version: Some(1),
            capability_intent_version: Some(2),
            frame_meta_version: Some(2),
            media_recovery_version: None,
            udp_video_version: None,
            udp_video_port: None,
            peer_id: self.identity.peer_id().to_owned(),
            platform: Some("linux".to_owned()),
            device_name: Some(self.config.device_name.clone()),
            app_version: Some(env!("CARGO_PKG_VERSION").to_owned()),
            pairing_token: None,
            supported_roles: if source { 1 } else { 2 },
            desired_role: source.then_some(SessionHelloRoleV1::Source),
            accepted_role: None,
            projection: source.then_some(SessionHelloProjectionV1::Mirror),
            caps: Some(SessionHelloCapsV1 {
                codecs: SC_SESSION_HELLO_CODEC_H264_V1,
                max_width: None,
                max_height: None,
                screen_width: None,
                screen_height: None,
                scale: None,
                refresh_rate: None,
                refresh_rate_max: None,
                hidpi: None,
                pen: None,
                hdr_hlg: None,
                hdr_pq: None,
            }),
            enrollment_key: source.then_some(self.identity.public_key()),
            challenge: None,
            needs_pairing: None,
        }
    }

    fn local_hello_ack(&self, challenge: Option<[u8; 32]>, enrollment: bool) -> SessionHelloWireV1 {
        let mut wire = self.local_hello(SessionHelloWireKindV1::HelloAck);
        wire.accepted_role = Some(SessionHelloRoleV1::Receiver);
        wire.desired_role = None;
        wire.projection = None;
        wire.enrollment_key = enrollment.then_some(self.identity.public_key());
        wire.challenge = challenge;
        wire.needs_pairing = challenge.map(|_| enrollment);
        wire
    }
}
