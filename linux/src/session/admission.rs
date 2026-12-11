use std::collections::VecDeque;
use std::io;

use super::driver::SessionDriver;
use super::types::{DriverError, UiEvent};
use superconnect_core::admission::{AdmissionEffect, AdmissionEvent, TimerToken};
use superconnect_core::secure_connection::SecureConnectionEvent;
use superconnect_core::session::SessionEvent;
use superconnect_core::{
    encode_control_error_wire_v1, SC_CONTROL_ERROR_REASON_SESSION_BUSY_V1,
    SC_CONTROL_ERROR_REASON_SESSION_CAPACITY_V1,
};

impl SessionDriver {
    pub(super) fn accept_connection<W>(&mut self, write: &mut W) -> bool
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        let admission = std::sync::Arc::clone(&self.admission);
        let effects = match admission.lock() {
            Ok(mut pool) => pool.apply(AdmissionEvent::Accepted { owner: self.owner }),
            Err(_) => {
                self.report_error(DriverError::AdmissionUnavailable);
                self.close_requested = true;
                self.events.push(UiEvent::CloseTransport);
                return false;
            }
        };
        let mut accepted = true;
        for effect in effects {
            match effect {
                AdmissionEffect::ArmTimer {
                    owner,
                    token,
                    timeout_ms,
                    ..
                } => {
                    self.events.push(UiEvent::ArmAdmissionTimer {
                        owner: owner.get(),
                        token: token.get(),
                        timeout_ms,
                    });
                }
                AdmissionEffect::CancelTimer { owner, token } => {
                    self.events.push(UiEvent::CancelAdmissionTimer {
                        owner: owner.get(),
                        token: token.get(),
                    });
                }
                AdmissionEffect::RejectBusy { .. } => {
                    accepted = false;
                    self.events.push(UiEvent::AdmissionRejected { busy: true });
                    self.write_admission_error(SC_CONTROL_ERROR_REASON_SESSION_BUSY_V1, write);
                }
                AdmissionEffect::RejectCapacity { .. } => {
                    accepted = false;
                    self.events.push(UiEvent::AdmissionRejected { busy: false });
                    self.write_admission_error(SC_CONTROL_ERROR_REASON_SESSION_CAPACITY_V1, write);
                }
                AdmissionEffect::Claim { .. } => {
                    accepted = false;
                    self.report_error(DriverError::CoreRejected);
                }
                AdmissionEffect::Close { .. }
                | AdmissionEffect::PendingReleased { .. }
                | AdmissionEffect::ActiveReleased { .. } => {}
            }
        }
        self.admission_accepted = accepted;
        if !accepted {
            self.close_requested = true;
            self.events.push(UiEvent::CloseTransport);
        }
        accepted
    }

    pub(super) fn apply_admission_event<W>(
        &mut self,
        event: AdmissionEvent,
        _write: &mut W,
        pending: &mut VecDeque<SecureConnectionEvent>,
    ) -> bool
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        let admission = std::sync::Arc::clone(&self.admission);
        let effects = match admission.lock() {
            Ok(mut pool) => pool.apply(event),
            Err(_) => {
                self.report_error(DriverError::AdmissionUnavailable);
                return false;
            }
        };
        let mut claimed = false;
        for effect in effects {
            match effect {
                AdmissionEffect::ArmTimer {
                    owner,
                    token,
                    timeout_ms,
                    ..
                } => {
                    self.events.push(UiEvent::ArmAdmissionTimer {
                        owner: owner.get(),
                        token: token.get(),
                        timeout_ms,
                    });
                }
                AdmissionEffect::CancelTimer { owner, token } => {
                    self.events.push(UiEvent::CancelAdmissionTimer {
                        owner: owner.get(),
                        token: token.get(),
                    });
                }
                AdmissionEffect::Claim { owner } => claimed = owner == self.owner,
                AdmissionEffect::RejectBusy { .. } => {
                    self.events.push(UiEvent::AdmissionRejected { busy: true })
                }
                AdmissionEffect::RejectCapacity { .. } => {
                    self.events.push(UiEvent::AdmissionRejected { busy: false })
                }
                AdmissionEffect::Close { .. } => pending.push_back(SecureConnectionEvent::Session(
                    SessionEvent::TransportFailed {
                        generation: self.config.generation,
                    },
                )),
                AdmissionEffect::PendingReleased { .. }
                | AdmissionEffect::ActiveReleased { .. } => {}
            }
        }
        claimed
    }

    pub(super) fn release_admission(&mut self) {
        let admission = std::sync::Arc::clone(&self.admission);
        let effects = match admission.lock() {
            Ok(mut pool) => pool.apply(AdmissionEvent::Closed { owner: self.owner }),
            Err(_) => {
                self.report_error(DriverError::AdmissionUnavailable);
                return;
            }
        };
        for effect in effects {
            if let AdmissionEffect::CancelTimer { owner, token } = effect {
                self.events.push(UiEvent::CancelAdmissionTimer {
                    owner: owner.get(),
                    token: token.get(),
                });
            }
        }
        self.admission_accepted = false;
    }

    pub(super) fn admission_timer_fired<W>(&mut self, value: u64, write: &mut W)
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        if value == 0 {
            return;
        }
        let token = TimerToken::new(value);
        let admission = std::sync::Arc::clone(&self.admission);
        let effects = match admission.lock() {
            Ok(mut pool) => pool.apply(AdmissionEvent::TimedOut {
                owner: self.owner,
                token,
            }),
            Err(_) => {
                self.report_error(DriverError::AdmissionUnavailable);
                return;
            }
        };
        let mut timed_out = false;
        for effect in effects {
            match effect {
                AdmissionEffect::CancelTimer { owner, token } => {
                    self.events.push(UiEvent::CancelAdmissionTimer {
                        owner: owner.get(),
                        token: token.get(),
                    });
                }
                AdmissionEffect::Close { .. } => timed_out = true,
                _ => {}
            }
        }
        if timed_out && self.started {
            self.dispatch_session(
                SessionEvent::TransportFailed {
                    generation: self.config.generation,
                },
                write,
            );
        }
    }

    pub(super) fn arm_handshake_timer(
        &mut self,
        token: superconnect_core::session::TimerToken,
        timeout_ms: u64,
    ) {
        self.current_handshake_timer = Some(token);
        self.events.push(UiEvent::ArmHandshakeTimer {
            generation: self.config.generation,
            token,
            timeout_ms,
        });
    }

    pub(super) fn rearm_handshake_for_pairing(&mut self) {
        self.rearm_handshake_timer(superconnect_core::admission::PAIRING_TIMEOUT_MS);
    }

    pub(super) fn rearm_handshake_for_authentication(&mut self) {
        self.rearm_handshake_timer(superconnect_core::admission::AUTHENTICATION_TIMEOUT_MS);
    }

    fn rearm_handshake_timer(&mut self, timeout_ms: u64) {
        if !self.terminal {
            if let Some(token) = self.current_handshake_timer {
                self.events.push(UiEvent::CancelHandshakeTimer {
                    generation: self.config.generation,
                    token,
                });
                self.events.push(UiEvent::ArmHandshakeTimer {
                    generation: self.config.generation,
                    token,
                    timeout_ms,
                });
            }
        }
    }

    fn write_admission_error<W>(&mut self, detail: u32, write: &mut W)
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        if let Ok(json) = encode_control_error_wire_v1(detail) {
            if !self.write_control(json.as_bytes(), write) {
                self.report_error(DriverError::TransportWrite);
            }
        }
    }
}
