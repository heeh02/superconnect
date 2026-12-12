use super::effects::ConnectionEffect;
use super::types::*;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct DialAttempt {
    pub(super) id: DialAttemptId,
    pub(super) endpoint: EndpointId,
    pub(super) route: DriverRoute,
}

/// Deterministic connection policy with no retained platform resources.
#[derive(Debug, PartialEq, Eq)]
pub struct ScConnectionRecovery {
    pub(super) config: ConnectionRecoveryConfig,
    pub(super) phase: RecoveryPhase,
    pub(super) path_generation: PathGeneration,
    pub(super) path: Option<PathState>,
    pub(super) discovery_generation: Option<DiscoveryGeneration>,
    pub(super) endpoint: Option<EndpointId>,
    pub(super) attempt: Option<DialAttempt>,
    pub(super) retry_timer: Option<TimerToken>,
    pub(super) recovery_timer: Option<TimerToken>,
    pub(super) session: Option<SessionGeneration>,
    pub(super) backoff_step: usize,
    pub(super) next_request_id: u64,
}

impl ScConnectionRecovery {
    pub fn new(config: ConnectionRecoveryConfig) -> Self {
        Self::from_seed(config, 1)
    }

    pub fn with_request_seed(
        config: ConnectionRecoveryConfig,
        first_request_id: u64,
    ) -> Result<Self, ConnectionRecoveryConfigError> {
        if first_request_id == 0 {
            return Err(ConnectionRecoveryConfigError::InvalidRequestSeed);
        }
        Ok(Self::from_seed(config, first_request_id))
    }

    fn from_seed(config: ConnectionRecoveryConfig, first_request_id: u64) -> Self {
        Self {
            config,
            phase: RecoveryPhase::Idle,
            path_generation: PathGeneration::INVALID,
            path: None,
            discovery_generation: None,
            endpoint: None,
            attempt: None,
            retry_timer: None,
            recovery_timer: None,
            session: None,
            backoff_step: 0,
            next_request_id: first_request_id,
        }
    }

    pub fn apply(&mut self, event: ConnectionEvent) -> Vec<ConnectionEffect> {
        if matches!(
            self.phase,
            RecoveryPhase::Terminal | RecoveryPhase::Cancelled
        ) {
            return Vec::new();
        }
        let effects = match event {
            ConnectionEvent::Start => self.start(),
            ConnectionEvent::UserDisconnected => self.user_disconnected(),
            _ if self.phase == RecoveryPhase::Idle => Vec::new(),
            ConnectionEvent::PathChanged { generation, state } => {
                self.path_changed(generation, state)
            }
            ConnectionEvent::EndpointObserved {
                generation,
                endpoint,
            } => self.endpoint_observed(generation, endpoint),
            ConnectionEvent::DiscoveryUnavailable { generation } => {
                self.discovery_unavailable(generation)
            }
            ConnectionEvent::DialStarted { attempt } => self.dial_started(attempt),
            ConnectionEvent::DialFailed { attempt, failure } => self.dial_failed(attempt, failure),
            ConnectionEvent::DialSucceeded { attempt } => self.dial_succeeded(attempt),
            ConnectionEvent::TimerFired { token } => self.timer_fired(token),
            ConnectionEvent::HeartbeatExpired { session } => self.heartbeat_expired(session),
            ConnectionEvent::ConnectionLost { session, failure } => {
                self.connection_lost(session, failure)
            }
        };
        debug_assert!(effects.len() <= MAX_EFFECTS_PER_EVENT);
        debug_assert!(self.invariants_hold());
        effects
    }

    pub const fn snapshot(&self) -> ConnectionRecoverySnapshot {
        ConnectionRecoverySnapshot {
            phase: self.phase,
            path_generation: self.path_generation,
            path: self.path,
            discovery_generation: self.discovery_generation,
            endpoint: self.endpoint,
            attempt: match self.attempt {
                Some(attempt) => Some(attempt.id),
                None => None,
            },
            retry_timer: self.retry_timer,
            recovery_timer: self.recovery_timer,
            session: self.session,
            backoff_step: self.backoff_step,
        }
    }

    fn start(&mut self) -> Vec<ConnectionEffect> {
        if self.phase != RecoveryPhase::Idle {
            return Vec::new();
        }
        let Some(first_id) = self.reserve_ids(2) else {
            return self.identifier_space_exhausted();
        };
        let window = TimerToken::new(first_id);
        let discovery = DiscoveryGeneration::new(first_id.saturating_add(1));
        self.phase = RecoveryPhase::Recovering;
        self.recovery_timer = Some(window);
        self.discovery_generation = Some(discovery);
        vec![
            ConnectionEffect::NotifyRecovering {
                reason: RecoveryReason::InitialConnect,
            },
            ConnectionEffect::ArmTimer {
                token: window,
                kind: TimerKind::RecoveryWindow,
                delay_ms: self.config.recovery_window_ms,
            },
            ConnectionEffect::RefreshDiscovery {
                generation: discovery,
            },
            ConnectionEffect::WaitForPath {
                after_generation: self.path_generation,
            },
        ]
    }

    fn path_changed(
        &mut self,
        generation: PathGeneration,
        state: PathState,
    ) -> Vec<ConnectionEffect> {
        if generation == PathGeneration::INVALID || generation <= self.path_generation {
            return Vec::new();
        }

        if self.phase == RecoveryPhase::Connected {
            return self.connected_path_changed(generation, state);
        }

        let Some(first_id) = self.reserve_ids(1) else {
            return self.identifier_space_exhausted();
        };
        let discovery = DiscoveryGeneration::new(first_id);
        let mut effects = Vec::new();
        self.cancel_attempt(&mut effects);
        self.cancel_retry_timer(&mut effects);
        self.path_generation = generation;
        self.path = Some(state);
        self.endpoint = None;
        self.discovery_generation = Some(discovery);
        self.backoff_step = 0;
        self.phase = RecoveryPhase::Recovering;
        effects.push(ConnectionEffect::NotifyRecovering {
            reason: match state {
                PathState::Unavailable => RecoveryReason::PathUnavailable,
                PathState::Available { .. } => RecoveryReason::PathRestored,
            },
        });
        effects.push(ConnectionEffect::RefreshDiscovery {
            generation: discovery,
        });
        if state == PathState::Unavailable {
            effects.push(ConnectionEffect::WaitForPath {
                after_generation: generation,
            });
        }
        effects
    }

    fn connected_path_changed(
        &mut self,
        generation: PathGeneration,
        state: PathState,
    ) -> Vec<ConnectionEffect> {
        let id_count = if state == PathState::Unavailable {
            2
        } else {
            1
        };
        let Some(first_id) = self.reserve_ids(id_count) else {
            return self.identifier_space_exhausted();
        };
        self.path_generation = generation;
        self.path = Some(state);
        self.endpoint = None;
        let mut effects = Vec::new();

        if state == PathState::Unavailable {
            self.close_session(&mut effects);
            let window = TimerToken::new(first_id);
            let discovery = DiscoveryGeneration::new(first_id.saturating_add(1));
            self.recovery_timer = Some(window);
            self.discovery_generation = Some(discovery);
            self.phase = RecoveryPhase::Recovering;
            self.backoff_step = 0;
            effects.push(ConnectionEffect::NotifyRecovering {
                reason: RecoveryReason::PathUnavailable,
            });
            effects.push(ConnectionEffect::ArmTimer {
                token: window,
                kind: TimerKind::RecoveryWindow,
                delay_ms: self.config.recovery_window_ms,
            });
            effects.push(ConnectionEffect::RefreshDiscovery {
                generation: discovery,
            });
            effects.push(ConnectionEffect::WaitForPath {
                after_generation: generation,
            });
        } else {
            let discovery = DiscoveryGeneration::new(first_id);
            self.discovery_generation = Some(discovery);
            effects.push(ConnectionEffect::RefreshDiscovery {
                generation: discovery,
            });
        }
        effects
    }

    fn endpoint_observed(
        &mut self,
        generation: DiscoveryGeneration,
        endpoint: EndpointId,
    ) -> Vec<ConnectionEffect> {
        if endpoint == EndpointId::INVALID || self.discovery_generation != Some(generation) {
            return Vec::new();
        }
        if self.phase == RecoveryPhase::Connected {
            self.endpoint = Some(endpoint);
            return Vec::new();
        }
        if !matches!(self.path, Some(PathState::Available { .. })) {
            self.endpoint = Some(endpoint);
            return Vec::new();
        }
        if self
            .attempt
            .is_some_and(|attempt| attempt.endpoint == endpoint)
        {
            self.endpoint = Some(endpoint);
            return Vec::new();
        }
        let Some(first_id) = self.reserve_ids(1) else {
            return self.identifier_space_exhausted();
        };

        let mut effects = Vec::new();
        self.cancel_attempt(&mut effects);
        self.cancel_retry_timer(&mut effects);
        let attempt = DialAttempt {
            id: DialAttemptId::new(first_id),
            endpoint,
            route: DriverRoute::PreferredInterface,
        };
        self.endpoint = Some(endpoint);
        self.attempt = Some(attempt);
        self.phase = RecoveryPhase::Dialing;
        effects.push(ConnectionEffect::Dial {
            attempt: attempt.id,
            endpoint,
            route: attempt.route,
        });
        effects
    }

    fn discovery_unavailable(&mut self, generation: DiscoveryGeneration) -> Vec<ConnectionEffect> {
        if self.discovery_generation == Some(generation) {
            self.endpoint = None;
        }
        Vec::new()
    }

    fn dial_started(&mut self, attempt: DialAttemptId) -> Vec<ConnectionEffect> {
        if !self.attempt.is_some_and(|current| current.id == attempt) {
            return Vec::new();
        }
        Vec::new()
    }

    fn dial_failed(
        &mut self,
        attempt_id: DialAttemptId,
        failure: ConnectionFailure,
    ) -> Vec<ConnectionEffect> {
        let Some(attempt) = self.attempt.filter(|attempt| attempt.id == attempt_id) else {
            return Vec::new();
        };
        self.attempt = None;
        if let Some(reason) = failure.terminal_reason() {
            return self.transition_terminal(reason, RecoveryPhase::Terminal);
        }

        if failure == ConnectionFailure::PathLost {
            self.path = Some(PathState::Unavailable);
        }
        if attempt.route == DriverRoute::PreferredInterface
            && failure.allows_default_route_fallback()
            && matches!(
                self.path,
                Some(PathState::Available {
                    default_route_ready: true
                })
            )
            && self.endpoint == Some(attempt.endpoint)
        {
            let Some(first_id) = self.reserve_ids(1) else {
                return self.identifier_space_exhausted();
            };
            let fallback = DialAttempt {
                id: DialAttemptId::new(first_id),
                endpoint: attempt.endpoint,
                route: DriverRoute::DefaultRoute,
            };
            self.attempt = Some(fallback);
            self.phase = RecoveryPhase::Dialing;
            return vec![
                ConnectionEffect::NotifyRecovering {
                    reason: failure.recovery_reason(),
                },
                ConnectionEffect::Dial {
                    attempt: fallback.id,
                    endpoint: fallback.endpoint,
                    route: fallback.route,
                },
            ];
        }

        self.schedule_retry(failure.recovery_reason())
    }

    fn dial_succeeded(&mut self, attempt_id: DialAttemptId) -> Vec<ConnectionEffect> {
        let Some(attempt) = self.attempt.filter(|attempt| attempt.id == attempt_id) else {
            return Vec::new();
        };
        self.attempt = None;
        let mut effects = Vec::new();
        self.cancel_retry_timer(&mut effects);
        self.cancel_recovery_timer(&mut effects);
        let session = SessionGeneration::new(attempt.id.get());
        self.session = Some(session);
        self.phase = RecoveryPhase::Connected;
        self.backoff_step = 0;
        effects.push(ConnectionEffect::NotifyConnected { session });
        effects
    }

    fn timer_fired(&mut self, token: TimerToken) -> Vec<ConnectionEffect> {
        if self.recovery_timer == Some(token) {
            self.recovery_timer = None;
            return self.transition_terminal(
                TerminalReason::RecoveryWindowExpired,
                RecoveryPhase::Terminal,
            );
        }
        if self.retry_timer != Some(token) {
            return Vec::new();
        }
        self.retry_timer = None;

        let Some(first_id) = self.reserve_ids(2) else {
            return self.identifier_space_exhausted();
        };
        let discovery = DiscoveryGeneration::new(first_id);
        let next_retry = TimerToken::new(first_id.saturating_add(1));
        // An endpoint handle can change on every refresh of the same address.
        // Advance only for a timer that actually elapsed, never a cancelled one.
        self.backoff_step = (self.backoff_step + 1).min(self.config.retry_delay_count);
        let delay_ms = self.config.retry_delay(self.backoff_step);
        self.endpoint = None;
        self.discovery_generation = Some(discovery);
        let mut effects = vec![
            ConnectionEffect::RefreshDiscovery {
                generation: discovery,
            },
            ConnectionEffect::ArmTimer {
                token: next_retry,
                kind: TimerKind::Retry,
                delay_ms,
            },
        ];
        self.retry_timer = Some(next_retry);
        if self.path == Some(PathState::Unavailable) {
            effects.push(ConnectionEffect::WaitForPath {
                after_generation: self.path_generation,
            });
        }
        effects
    }
}
