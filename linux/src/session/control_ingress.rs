use std::io;

use super::driver::SessionDriver;
use super::media::has_annex_b_start_code;
use super::types::{DriverError, Role, UiEvent};
use superconnect_core::control_envelope::decode_control_caps_update_v1;
use superconnect_core::media_recovery::{
    decode_keyframe_request_wire_v1, decode_video_config_wire_v1,
};
use superconnect_core::receiver_progress::decode_receiver_progress_wire_v1;
use superconnect_core::session::{
    decode_session_control_wire_v1, SessionControlWireKindV1, SessionEvent, SessionPhase,
};
use superconnect_core::wire::{decode_video_meta, VideoMetaDecode};
use superconnect_core::{SC_CONTROL_KIND_BYE_V1, SC_CONTROL_KIND_PING_V1, SC_CONTROL_KIND_PONG_V1};

impl SessionDriver {
    pub(super) fn receive_session_control<W>(&mut self, kind: u32, bytes: &[u8], write: &mut W)
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        if self.connection.session_phase() != SessionPhase::Ready
            && self.connection.session_phase() != SessionPhase::Streaming
            && kind != SC_CONTROL_KIND_BYE_V1
        {
            self.protocol_failure(write);
            return;
        }
        let Ok(message) = decode_session_control_wire_v1(bytes) else {
            self.protocol_failure(write);
            return;
        };
        match (kind, message.kind) {
            (SC_CONTROL_KIND_PING_V1, SessionControlWireKindV1::Ping) => {
                let pong = superconnect_core::session::SessionControlWireV1::pong(
                    message.sequence,
                    message.t0,
                    None,
                    None,
                );
                match superconnect_core::session::encode_session_control_wire_v1(pong) {
                    Ok(json) if self.write_control(json.as_bytes(), write) => {}
                    _ => {
                        self.report_error(DriverError::TransportWrite);
                        self.dispatch_session(
                            SessionEvent::TransportFailed {
                                generation: self.config.generation,
                            },
                            write,
                        );
                    }
                }
            }
            (SC_CONTROL_KIND_PONG_V1, SessionControlWireKindV1::Pong) => {
                self.events.push(UiEvent::Pong {
                    sequence: message.sequence,
                    t0: message.t0,
                    t1: message.t1,
                    t2: message.t2,
                });
            }
            (SC_CONTROL_KIND_BYE_V1, SessionControlWireKindV1::Bye) => {
                self.events.push(UiEvent::PeerBye);
                self.dispatch_session(
                    SessionEvent::CloseRequested {
                        generation: self.config.generation,
                    },
                    write,
                );
            }
            _ => self.protocol_failure(write),
        }
    }

    pub(super) fn receive_caps_update<W>(&mut self, bytes: &[u8], write: &mut W)
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        if !self.is_ready() {
            self.protocol_failure(write);
            return;
        }
        let Ok(value) = decode_control_caps_update_v1(bytes) else {
            self.protocol_failure(write);
            return;
        };
        if value.codecs & superconnect_core::SC_SESSION_HELLO_CODEC_H264_V1 == 0 {
            self.protocol_failure(write);
            return;
        }
        self.events.push(UiEvent::PeerCapabilitiesUpdated(value));
    }

    pub(super) fn receive_receiver_progress<W>(&mut self, bytes: &[u8], write: &mut W)
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        if self.config.role != Role::Source || !self.is_ready() {
            self.protocol_failure(write);
            return;
        }
        let Ok(value) = decode_receiver_progress_wire_v1(bytes) else {
            self.protocol_failure(write);
            return;
        };
        self.events.push(UiEvent::ReceiverProgress(value));
    }

    pub(super) fn receive_video_config<W>(&mut self, bytes: &[u8], write: &mut W)
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        if self.config.role != Role::Receiver || !self.is_ready() {
            self.protocol_failure(write);
            return;
        }
        match decode_video_config_wire_v1(bytes) {
            Ok(value) => self.events.push(UiEvent::VideoConfig(value)),
            Err(_) => self.protocol_failure(write),
        }
    }

    pub(super) fn receive_keyframe_request<W>(&mut self, bytes: &[u8], write: &mut W)
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        if self.config.role != Role::Source || !self.is_ready() {
            self.protocol_failure(write);
            return;
        }
        match decode_keyframe_request_wire_v1(bytes) {
            Ok(value) => self.events.push(UiEvent::KeyframeRequested(value)),
            Err(_) => self.protocol_failure(write),
        }
    }

    pub(super) fn route_video<W>(&mut self, payload: &[u8], write: &mut W)
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        if self.config.role != Role::Receiver || !self.is_ready() {
            self.protocol_failure(write);
            return;
        }
        let VideoMetaDecode::Valid {
            wire_version: 2,
            fields,
            rest,
        } = decode_video_meta(payload)
        else {
            self.protocol_failure(write);
            return;
        };
        if rest.is_empty() || !has_annex_b_start_code(rest) {
            self.protocol_failure(write);
            return;
        }
        if self.connection.session_phase() == SessionPhase::Ready {
            self.dispatch_session(
                SessionEvent::StreamingStarted {
                    generation: self.config.generation,
                },
                write,
            );
        }
        self.events.push(UiEvent::Video {
            meta: fields,
            annex_b: rest.to_vec(),
        });
    }

    pub(super) fn protocol_failure<W>(&mut self, write: &mut W)
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        self.report_error(DriverError::MalformedPeerMessage);
        if self.started && !self.terminal {
            self.dispatch_session(
                SessionEvent::TransportFailed {
                    generation: self.config.generation,
                },
                write,
            );
        }
    }
}
