use super::effects::ConnectionEffect;
use super::reducer::ScConnectionRecovery;
use super::types::*;

impl ScConnectionRecovery {
    pub(super) fn heartbeat_expired(
        &mut self,
        session: SessionGeneration,
    ) -> Vec<ConnectionEffect> {
        if self.session != Some(session) {
            return Vec::new();
        }
        self.recover_connected(RecoveryReason::HeartbeatExpired, false)
    }

    pub(super) fn connection_lost(
        &mut self,
        session: SessionGeneration,
        failure: ConnectionFailure,
    ) -> Vec<ConnectionEffect> {
        if self.session != Some(session) {
            return Vec::new();
        }
        if let Some(reason) = failure.terminal_reason() {
            let mut effects = Vec::new();
            self.close_session(&mut effects);
            effects.extend(self.transition_terminal(reason, RecoveryPhase::Terminal));
            return effects;
        }
        self.recover_connected(
            failure.recovery_reason(),
            failure == ConnectionFailure::PathLost,
        )
    }

    fn recover_connected(
        &mut self,
        reason: RecoveryReason,
        mark_path_unavailable: bool,
    ) -> Vec<ConnectionEffect> {
        let Some(first_id) = self.reserve_ids(2) else {
            return self.identifier_space_exhausted();
        };
        let window = TimerToken::new(first_id);
        let discovery = DiscoveryGeneration::new(first_id.saturating_add(1));
        let mut effects = Vec::new();
        self.close_session(&mut effects);
        if mark_path_unavailable {
            self.path = Some(PathState::Unavailable);
        }
        self.endpoint = None;
        self.discovery_generation = Some(discovery);
        self.recovery_timer = Some(window);
        self.retry_timer = None;
        self.backoff_step = 0;
        self.phase = RecoveryPhase::Recovering;
        effects.push(ConnectionEffect::NotifyRecovering { reason });
        effects.push(ConnectionEffect::ArmTimer {
            token: window,
            kind: TimerKind::RecoveryWindow,
            delay_ms: self.config.recovery_window_ms,
        });
        effects.push(ConnectionEffect::RefreshDiscovery {
            generation: discovery,
        });
        if self.path == Some(PathState::Unavailable) {
            effects.push(ConnectionEffect::WaitForPath {
                after_generation: self.path_generation,
            });
        }
        effects
    }

    pub(super) fn schedule_retry(&mut self, reason: RecoveryReason) -> Vec<ConnectionEffect> {
        let Some(first_id) = self.reserve_ids(2) else {
            return self.identifier_space_exhausted();
        };
        let discovery = DiscoveryGeneration::new(first_id);
        let retry = TimerToken::new(first_id.saturating_add(1));
        let delay_ms = self.config.retry_delay(self.backoff_step);
        self.backoff_step = (self.backoff_step + 1).min(self.config.retry_delay_count);
        self.phase = RecoveryPhase::Recovering;
        self.endpoint = None;
        self.discovery_generation = Some(discovery);
        self.retry_timer = Some(retry);
        let mut effects = vec![
            ConnectionEffect::NotifyRecovering { reason },
            ConnectionEffect::RefreshDiscovery {
                generation: discovery,
            },
            ConnectionEffect::ArmTimer {
                token: retry,
                kind: TimerKind::Retry,
                delay_ms,
            },
        ];
        if self.path == Some(PathState::Unavailable) {
            effects.push(ConnectionEffect::WaitForPath {
                after_generation: self.path_generation,
            });
        }
        effects
    }

    pub(super) fn user_disconnected(&mut self) -> Vec<ConnectionEffect> {
        self.transition_terminal(TerminalReason::UserCancelled, RecoveryPhase::Cancelled)
    }

    pub(super) fn transition_terminal(
        &mut self,
        reason: TerminalReason,
        phase: RecoveryPhase,
    ) -> Vec<ConnectionEffect> {
        let mut effects = Vec::new();
        self.cancel_attempt(&mut effects);
        self.cancel_retry_timer(&mut effects);
        self.cancel_recovery_timer(&mut effects);
        self.close_session(&mut effects);
        self.discovery_generation = None;
        self.endpoint = None;
        self.backoff_step = 0;
        self.phase = phase;
        effects.push(ConnectionEffect::NotifyTerminal { reason });
        effects
    }

    pub(super) fn identifier_space_exhausted(&mut self) -> Vec<ConnectionEffect> {
        self.transition_terminal(
            TerminalReason::IdentifierSpaceExhausted,
            RecoveryPhase::Terminal,
        )
    }

    pub(super) fn cancel_attempt(&mut self, effects: &mut Vec<ConnectionEffect>) {
        if let Some(attempt) = self.attempt.take() {
            effects.push(ConnectionEffect::CancelAttempt {
                attempt: attempt.id,
            });
        }
    }

    pub(super) fn cancel_retry_timer(&mut self, effects: &mut Vec<ConnectionEffect>) {
        if let Some(token) = self.retry_timer.take() {
            effects.push(ConnectionEffect::CancelTimer { token });
        }
    }

    pub(super) fn cancel_recovery_timer(&mut self, effects: &mut Vec<ConnectionEffect>) {
        if let Some(token) = self.recovery_timer.take() {
            effects.push(ConnectionEffect::CancelTimer { token });
        }
    }

    pub(super) fn close_session(&mut self, effects: &mut Vec<ConnectionEffect>) {
        if let Some(session) = self.session.take() {
            effects.push(ConnectionEffect::CloseSession { session });
        }
    }

    pub(super) fn reserve_ids(&mut self, count: u64) -> Option<u64> {
        if count == 0 || self.next_request_id == 0 {
            return None;
        }
        let first = self.next_request_id;
        let last = first.checked_add(count.checked_sub(1)?)?;
        self.next_request_id = last.checked_add(1).unwrap_or(0);
        Some(first)
    }

    pub(super) fn invariants_hold(&self) -> bool {
        let terminal_clear = !matches!(
            self.phase,
            RecoveryPhase::Terminal | RecoveryPhase::Cancelled
        ) || (self.attempt.is_none()
            && self.retry_timer.is_none()
            && self.recovery_timer.is_none()
            && self.session.is_none());
        let connected_valid = self.phase != RecoveryPhase::Connected
            || (self.session.is_some()
                && self.attempt.is_none()
                && self.retry_timer.is_none()
                && self.recovery_timer.is_none());
        terminal_clear
            && connected_valid
            && !(self.attempt.is_some() && self.session.is_some())
            && self.backoff_step <= self.config.retry_delay_count
            && self.config.retry_delay_count <= MAX_BACKOFF_STEPS
    }
}
