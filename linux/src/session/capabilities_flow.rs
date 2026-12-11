use std::collections::VecDeque;
use std::io;

use super::driver::SessionDriver;
use super::types::{DriverError, Role};
use crate::capabilities::Capabilities;
use superconnect_core::capability::MediaRole;
use superconnect_core::collaboration_intent::LocalRole;
use superconnect_core::secure_connection::SecureConnectionEvent;
use superconnect_core::session::{BoundedPeerIdentity, OperationId, SessionEvent, SessionPhase};

impl SessionDriver {
    pub(super) fn begin_capabilities<W>(
        &mut self,
        operation: OperationId,
        peer: BoundedPeerIdentity,
        media_role: MediaRole,
        write: &mut W,
        pending: &mut VecDeque<SecureConnectionEvent>,
    ) where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        let peer_id = String::from_utf8_lossy(peer.as_bytes()).into_owned();
        if self.capability_operation.is_some() || self.capabilities.is_some() {
            self.report_error(DriverError::CoreRejected);
            pending.push_back(SecureConnectionEvent::Session(
                SessionEvent::CapabilitiesCommitted {
                    generation: self.config.generation,
                    operation,
                    success: false,
                },
            ));
            return;
        }
        self.capability_operation = Some(operation.get());
        let valid = self.connection.records_active()
            && media_role == self.config.role.media_role()
            && self
                .peer
                .as_ref()
                .is_some_and(|value| value.peer_id == peer_id);
        if !valid {
            self.report_error(DriverError::CoreRejected);
            self.finish_capabilities(false, pending);
            return;
        }
        let local = match self.config.role {
            Role::Source => LocalRole::Source,
            Role::Receiver => LocalRole::Sink,
        };
        let mut capability = match Capabilities::new(local, self.config.generation) {
            Ok(value) => value,
            Err(_) => {
                self.report_error(DriverError::CoreRejected);
                self.finish_capabilities(false, pending);
                return;
            }
        };
        let actions = match capability.start() {
            Ok(value) => value,
            Err(_) => {
                self.report_error(DriverError::CoreRejected);
                self.finish_capabilities(false, pending);
                return;
            }
        };
        self.capabilities = Some(capability);
        self.apply_capability_actions(actions, write, pending);
    }

    pub(super) fn receive_capability_profile<W>(
        &mut self,
        bytes: &[u8],
        write: &mut W,
        pending: &mut VecDeque<SecureConnectionEvent>,
    ) where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        if self.connection.session_phase() != SessionPhase::CapabilityCommit {
            self.fail_core(pending, DriverError::WrongPhase);
            return;
        }
        let Some(capability) = self.capabilities.as_mut() else {
            self.fail_core(pending, DriverError::WrongPhase);
            return;
        };
        match capability.peer_profile(bytes) {
            Ok(actions) => self.apply_capability_actions(actions, write, pending),
            Err(_) => {
                self.report_error(DriverError::MalformedPeerMessage);
                self.finish_capabilities(false, pending);
            }
        }
    }

    pub(super) fn receive_capability_message<W>(
        &mut self,
        bytes: &[u8],
        write: &mut W,
        pending: &mut VecDeque<SecureConnectionEvent>,
    ) where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        if self.connection.session_phase() != SessionPhase::CapabilityCommit {
            self.fail_core(pending, DriverError::WrongPhase);
            return;
        }
        let Some(capability) = self.capabilities.as_mut() else {
            self.fail_core(pending, DriverError::WrongPhase);
            return;
        };
        match capability.peer_message(bytes) {
            Ok(actions) => self.apply_capability_actions(actions, write, pending),
            Err(_) => {
                self.report_error(DriverError::MalformedPeerMessage);
                self.finish_capabilities(false, pending);
            }
        }
    }

    fn apply_capability_actions<W>(
        &mut self,
        actions: crate::capabilities::Actions,
        write: &mut W,
        pending: &mut VecDeque<SecureConnectionEvent>,
    ) where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        if self.capability_operation.is_none() {
            self.fail_core(pending, DriverError::WrongPhase);
            return;
        }
        for wire in actions.outbound {
            if !self.write_control(wire.as_bytes(), write) {
                self.report_error(DriverError::TransportWrite);
                self.finish_capabilities(false, pending);
                return;
            }
        }
        if actions.connected && !self.capability_connected {
            self.capability_connected = true;
            self.finish_capabilities(true, pending);
        }
    }

    fn finish_capabilities(
        &mut self,
        success: bool,
        pending: &mut VecDeque<SecureConnectionEvent>,
    ) {
        let Some(operation) = self.capability_operation.take() else {
            return;
        };
        self.capability_connected = success;
        self.capabilities = None;
        pending.push_back(SecureConnectionEvent::Session(
            SessionEvent::CapabilitiesCommitted {
                generation: self.config.generation,
                operation: OperationId::new(operation).expect("capability operation is nonzero"),
                success,
            },
        ));
    }
}
