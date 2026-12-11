use std::collections::VecDeque;
use std::io;

use super::driver::SessionDriver;
use super::types::DriverError;
use superconnect_core::control_envelope::ControlEnvelopeV1;
use superconnect_core::secure_connection::{SecureConnectionEvent, SecureInboundFrame};
use superconnect_core::session::SessionEvent;
use superconnect_core::{
    SC_CONTROL_KIND_AUTH_ACK_V1, SC_CONTROL_KIND_AUTH_V1, SC_CONTROL_KIND_BYE_V1,
    SC_CONTROL_KIND_CAPABILITY_INTENT_PROFILE_V2_V1, SC_CONTROL_KIND_CAPABILITY_INTENT_V2_V1,
    SC_CONTROL_KIND_CAPABILITY_V1, SC_CONTROL_KIND_CAPS_UPDATE_V1, SC_CONTROL_KIND_ERROR_V1,
    SC_CONTROL_KIND_HELLO_ACK_V1, SC_CONTROL_KIND_HELLO_V1, SC_CONTROL_KIND_PAIR_SECRET_V1,
    SC_CONTROL_KIND_PING_V1, SC_CONTROL_KIND_PONG_V1, SC_CONTROL_KIND_RECEIVER_PROGRESS_V1,
    SC_CONTROL_KIND_REQUEST_KEYFRAME_V1, SC_CONTROL_KIND_VIDEO_CONFIG_V1,
};

impl SessionDriver {
    pub(super) fn receive_one<W>(&mut self, bytes: &[u8], write: &mut W)
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        self.last_frame_processed = false;
        match self.connection.push_inbound(bytes) {
            Ok(mut frames) => {
                if frames.is_empty() {
                    return;
                }
                self.last_frame_processed = true;
                let frame = frames.remove(0);
                self.route_frame(frame, write);
            }
            Err(_) => {
                self.report_error(DriverError::MalformedPeerMessage);
                let effects = self.connection.take_pending_effects();
                if effects.is_empty() {
                    self.dispatch_session(
                        SessionEvent::TransportFailed {
                            generation: self.config.generation,
                        },
                        write,
                    );
                } else {
                    self.execute_effects(effects, write);
                }
            }
        }
    }

    fn route_frame<W>(&mut self, frame: SecureInboundFrame, write: &mut W)
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        match frame.channel {
            0 => {
                let Some(control) = frame.control else {
                    self.protocol_failure(write);
                    return;
                };
                self.route_control(control, &frame.payload, write);
            }
            1 => self.route_video(&frame.payload, write),
            _ => self.protocol_failure(write),
        }
    }

    fn route_control<W>(&mut self, control: ControlEnvelopeV1, payload: &[u8], write: &mut W)
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        let kind = control.kind;
        match kind {
            SC_CONTROL_KIND_HELLO_V1 => self.receive_hello(payload, write),
            SC_CONTROL_KIND_HELLO_ACK_V1 => self.receive_hello_ack(payload, write),
            SC_CONTROL_KIND_AUTH_V1
            | SC_CONTROL_KIND_AUTH_ACK_V1
            | SC_CONTROL_KIND_PAIR_SECRET_V1 => self.receive_auth(kind, payload, write),
            SC_CONTROL_KIND_CAPABILITY_INTENT_PROFILE_V2_V1 => {
                let mut pending = VecDeque::new();
                self.receive_capability_profile(payload, write, &mut pending);
                self.apply_pending(pending, write);
            }
            SC_CONTROL_KIND_CAPABILITY_INTENT_V2_V1 => {
                let mut pending = VecDeque::new();
                self.receive_capability_message(payload, write, &mut pending);
                self.apply_pending(pending, write);
            }
            SC_CONTROL_KIND_CAPABILITY_V1 => self.protocol_failure(write),
            SC_CONTROL_KIND_PING_V1 | SC_CONTROL_KIND_PONG_V1 | SC_CONTROL_KIND_BYE_V1 => {
                self.receive_session_control(kind, payload, write)
            }
            SC_CONTROL_KIND_VIDEO_CONFIG_V1 => self.receive_video_config(payload, write),
            SC_CONTROL_KIND_CAPS_UPDATE_V1 => self.receive_caps_update(payload, write),
            SC_CONTROL_KIND_RECEIVER_PROGRESS_V1 => self.receive_receiver_progress(payload, write),
            SC_CONTROL_KIND_REQUEST_KEYFRAME_V1 => self.receive_keyframe_request(payload, write),
            SC_CONTROL_KIND_ERROR_V1 => self.protocol_failure(write),
            _ => self.protocol_failure(write),
        }
    }

    pub(super) fn apply_pending<W>(
        &mut self,
        mut pending: std::collections::VecDeque<SecureConnectionEvent>,
        write: &mut W,
    ) where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        while let Some(event) = pending.pop_front() {
            match event {
                SecureConnectionEvent::Session(event) => self.dispatch_session(event, write),
                other => {
                    let effects = self.connection.apply(other);
                    self.execute_effects(effects, write);
                }
            }
        }
    }
}
