use std::io;
use zeroize::Zeroizing;

use super::driver::SessionDriver;
use super::types::{DriverError, Role};
use superconnect_core::media_recovery::{
    encode_keyframe_request_wire_v1, encode_video_config_wire_v1, KeyframeRequestReasonV1,
    VideoConfigWireV1,
};
use superconnect_core::session::{
    encode_session_control_wire_v1, SessionControlWireV1, SessionEvent, SessionPhase,
};
use superconnect_core::wire::{
    encode_video_meta, VideoFrameMeta, VIDEO_META_V2, VIDEO_META_V2_SIZE,
};

impl SessionDriver {
    pub(super) fn write_control<W>(&mut self, payload: &[u8], write: &mut W) -> bool
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        self.write_channel(0, payload, write)
    }

    fn write_channel<W>(&mut self, channel: u8, payload: &[u8], write: &mut W) -> bool
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        let Ok(frame) = self.connection.seal_outbound(channel, 0, payload) else {
            return false;
        };
        let frame = Zeroizing::new(frame);
        write(&frame).is_ok()
    }

    pub(super) fn send_bye<W>(&mut self, write: &mut W)
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        let json = match encode_session_control_wire_v1(SessionControlWireV1::bye()) {
            Ok(value) => value,
            Err(_) => {
                self.report_error(DriverError::MalformedPeerMessage);
                return;
            }
        };
        if !self.write_control(json.as_bytes(), write) {
            self.report_error(DriverError::TransportWrite);
            self.dispatch_session(
                SessionEvent::TransportFailed {
                    generation: self.config.generation,
                },
                write,
            );
        }
    }

    pub(super) fn send_video_inner<W>(
        &mut self,
        meta: VideoFrameMeta,
        annex_b: &[u8],
        write: &mut W,
    ) where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        if self.config.role != Role::Source {
            self.report_error(DriverError::WrongRole);
            return;
        }
        if !self.is_ready() || annex_b.is_empty() || !has_annex_b_start_code(annex_b) {
            self.report_error(if self.is_ready() {
                DriverError::MalformedPeerMessage
            } else {
                DriverError::WrongPhase
            });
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
        let mut payload = Zeroizing::new(Vec::with_capacity(VIDEO_META_V2_SIZE + annex_b.len()));
        let mut header = [0_u8; VIDEO_META_V2_SIZE];
        if encode_video_meta(&meta, VIDEO_META_V2, &mut header).is_err() {
            self.report_error(DriverError::MalformedPeerMessage);
            return;
        }
        payload.extend_from_slice(&header);
        payload.extend_from_slice(annex_b);
        if !self.write_channel(1, &payload, write) {
            self.report_error(DriverError::TransportWrite);
            self.dispatch_session(
                SessionEvent::TransportFailed {
                    generation: self.config.generation,
                },
                write,
            );
        }
    }

    pub(super) fn send_video_config_inner<W>(&mut self, config: VideoConfigWireV1, write: &mut W)
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        if self.config.role != Role::Source {
            self.report_error(DriverError::WrongRole);
            return;
        }
        if !self.is_ready() {
            self.report_error(DriverError::WrongPhase);
            return;
        }
        match encode_video_config_wire_v1(config) {
            Ok(json) if self.write_control(json.as_bytes(), write) => {}
            _ => {
                self.report_error(DriverError::MalformedPeerMessage);
                self.dispatch_session(
                    SessionEvent::TransportFailed {
                        generation: self.config.generation,
                    },
                    write,
                );
            }
        }
    }

    pub(super) fn send_ping_inner<W>(&mut self, sequence: u64, t0: Option<u64>, write: &mut W)
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        if !self.is_ready() {
            self.report_error(DriverError::WrongPhase);
            return;
        }
        let json = match encode_session_control_wire_v1(SessionControlWireV1::ping(sequence, t0)) {
            Ok(value) => value,
            Err(_) => {
                self.report_error(DriverError::MalformedPeerMessage);
                return;
            }
        };
        if !self.write_control(json.as_bytes(), write) {
            self.report_error(DriverError::TransportWrite);
            self.dispatch_session(
                SessionEvent::TransportFailed {
                    generation: self.config.generation,
                },
                write,
            );
        }
    }

    pub(super) fn send_keyframe_request<W>(
        &mut self,
        reason: KeyframeRequestReasonV1,
        write: &mut W,
    ) where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        if self.config.role != Role::Receiver {
            self.report_error(DriverError::WrongRole);
            return;
        }
        if !self.is_ready() {
            self.report_error(DriverError::WrongPhase);
            return;
        }
        match encode_keyframe_request_wire_v1(reason) {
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
}

pub(super) fn has_annex_b_start_code(bytes: &[u8]) -> bool {
    let zeroes = bytes.iter().take_while(|byte| **byte == 0).count();
    zeroes >= 2 && bytes.get(zeroes) == Some(&1)
}
