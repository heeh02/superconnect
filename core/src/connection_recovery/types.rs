pub const MAX_BACKOFF_STEPS: usize = 8;
pub const MAX_RETRY_DELAY_MS: u64 = 60_000;
pub const MAX_RECOVERY_WINDOW_MS: u64 = 15 * 60_000;
pub const MAX_EFFECTS_PER_EVENT: usize = 8;

pub use crate::session_generation::SessionGeneration;

macro_rules! id_type {
    ($name:ident) => {
        #[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
        pub struct $name(u64);

        impl $name {
            pub const INVALID: Self = Self(0);

            pub const fn new(value: u64) -> Self {
                Self(value)
            }

            pub const fn get(self) -> u64 {
                self.0
            }
        }
    };
}

id_type!(EndpointId);
id_type!(PathGeneration);
id_type!(DiscoveryGeneration);
id_type!(DialAttemptId);
id_type!(TimerToken);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PathState {
    Unavailable,
    Available { default_route_ready: bool },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DriverRoute {
    PreferredInterface,
    DefaultRoute,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ConnectionFailure {
    NetworkDown,
    NetworkUnreachable,
    PathLost,
    AddressChanged,
    Timeout,
    AuthenticationRejected,
    ProtocolIncompatible,
    UserCancelled,
}

impl ConnectionFailure {
    pub(super) const fn terminal_reason(self) -> Option<TerminalReason> {
        match self {
            Self::AuthenticationRejected => Some(TerminalReason::AuthenticationRejected),
            Self::ProtocolIncompatible => Some(TerminalReason::ProtocolIncompatible),
            Self::UserCancelled => Some(TerminalReason::UserCancelled),
            Self::NetworkDown
            | Self::NetworkUnreachable
            | Self::PathLost
            | Self::AddressChanged
            | Self::Timeout => None,
        }
    }

    pub(super) const fn recovery_reason(self) -> RecoveryReason {
        match self {
            Self::NetworkDown => RecoveryReason::NetworkDown,
            Self::NetworkUnreachable => RecoveryReason::NetworkUnreachable,
            Self::PathLost => RecoveryReason::PathLost,
            Self::AddressChanged => RecoveryReason::AddressChanged,
            Self::Timeout => RecoveryReason::Timeout,
            Self::AuthenticationRejected | Self::ProtocolIncompatible | Self::UserCancelled => {
                RecoveryReason::InitialConnect
            }
        }
    }

    pub(super) const fn allows_default_route_fallback(self) -> bool {
        matches!(
            self,
            Self::NetworkDown | Self::NetworkUnreachable | Self::Timeout
        )
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RecoveryReason {
    InitialConnect,
    PathUnavailable,
    PathRestored,
    NetworkDown,
    NetworkUnreachable,
    PathLost,
    AddressChanged,
    Timeout,
    HeartbeatExpired,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TerminalReason {
    AuthenticationRejected,
    ProtocolIncompatible,
    UserCancelled,
    RecoveryWindowExpired,
    IdentifierSpaceExhausted,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TimerKind {
    Retry,
    RecoveryWindow,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ConnectionEvent {
    Start,
    PathChanged {
        generation: PathGeneration,
        state: PathState,
    },
    EndpointObserved {
        generation: DiscoveryGeneration,
        endpoint: EndpointId,
    },
    DiscoveryUnavailable {
        generation: DiscoveryGeneration,
    },
    DialStarted {
        attempt: DialAttemptId,
    },
    DialFailed {
        attempt: DialAttemptId,
        failure: ConnectionFailure,
    },
    DialSucceeded {
        attempt: DialAttemptId,
    },
    TimerFired {
        token: TimerToken,
    },
    HeartbeatExpired {
        session: SessionGeneration,
    },
    ConnectionLost {
        session: SessionGeneration,
        failure: ConnectionFailure,
    },
    UserDisconnected,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ConnectionRecoveryConfigError {
    EmptyBackoff,
    TooManyBackoffSteps { requested: usize, maximum: usize },
    InvalidRetryDelay { index: usize },
    BackoffNotMonotonic { index: usize },
    InvalidRecoveryWindow,
    InvalidRequestSeed,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ConnectionRecoveryConfig {
    pub(super) retry_delays_ms: [u64; MAX_BACKOFF_STEPS],
    pub(super) retry_delay_count: usize,
    pub(super) recovery_window_ms: u64,
}

impl ConnectionRecoveryConfig {
    pub fn new(
        retry_delays_ms: &[u64],
        recovery_window_ms: u64,
    ) -> Result<Self, ConnectionRecoveryConfigError> {
        if retry_delays_ms.is_empty() {
            return Err(ConnectionRecoveryConfigError::EmptyBackoff);
        }
        if retry_delays_ms.len() > MAX_BACKOFF_STEPS {
            return Err(ConnectionRecoveryConfigError::TooManyBackoffSteps {
                requested: retry_delays_ms.len(),
                maximum: MAX_BACKOFF_STEPS,
            });
        }
        for (index, delay) in retry_delays_ms.iter().copied().enumerate() {
            if delay == 0 || delay > MAX_RETRY_DELAY_MS {
                return Err(ConnectionRecoveryConfigError::InvalidRetryDelay { index });
            }
            if index > 0 && delay < retry_delays_ms[index - 1] {
                return Err(ConnectionRecoveryConfigError::BackoffNotMonotonic { index });
            }
        }
        if recovery_window_ms == 0 || recovery_window_ms > MAX_RECOVERY_WINDOW_MS {
            return Err(ConnectionRecoveryConfigError::InvalidRecoveryWindow);
        }

        let mut bounded_delays = [0_u64; MAX_BACKOFF_STEPS];
        bounded_delays[..retry_delays_ms.len()].copy_from_slice(retry_delays_ms);
        Ok(Self {
            retry_delays_ms: bounded_delays,
            retry_delay_count: retry_delays_ms.len(),
            recovery_window_ms,
        })
    }

    pub(super) fn retry_delay(self, step: usize) -> u64 {
        let index = step.min(self.retry_delay_count.saturating_sub(1));
        self.retry_delays_ms.get(index).copied().unwrap_or(1)
    }
}

impl Default for ConnectionRecoveryConfig {
    fn default() -> Self {
        Self {
            retry_delays_ms: [250, 500, 1_000, 2_000, 5_000, 10_000, 10_000, 10_000],
            retry_delay_count: MAX_BACKOFF_STEPS,
            recovery_window_ms: 120_000,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RecoveryPhase {
    Idle,
    Recovering,
    Dialing,
    Connected,
    Terminal,
    Cancelled,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ConnectionRecoverySnapshot {
    pub phase: RecoveryPhase,
    pub path_generation: PathGeneration,
    pub path: Option<PathState>,
    pub discovery_generation: Option<DiscoveryGeneration>,
    pub endpoint: Option<EndpointId>,
    pub attempt: Option<DialAttemptId>,
    pub retry_timer: Option<TimerToken>,
    pub recovery_timer: Option<TimerToken>,
    pub session: Option<SessionGeneration>,
    pub backoff_step: usize,
}
