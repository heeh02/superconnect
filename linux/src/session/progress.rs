use std::io;

use super::driver::SessionDriver;
use super::types::{DriverError, Role};
use superconnect_core::receiver_progress::{
    encode_receiver_progress_wire_v1, ReceiverProgressWireV1,
};

impl SessionDriver {
    pub(super) fn send_receiver_progress_inner<W>(
        &mut self,
        progress: ReceiverProgressWireV1,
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
        let expected = u32::try_from(self.config.generation.get()).ok();
        if expected != Some(progress.session_generation) {
            self.report_error(DriverError::StaleGeneration);
            return;
        }
        let json = match encode_receiver_progress_wire_v1(progress) {
            Ok(value) => value,
            Err(_) => {
                self.report_error(DriverError::MalformedPeerMessage);
                return;
            }
        };
        if !self.write_control(json.as_bytes(), write) {
            self.report_error(DriverError::TransportWrite);
            self.dispatch_session(
                superconnect_core::session::SessionEvent::TransportFailed {
                    generation: self.config.generation,
                },
                write,
            );
        }
    }
}
