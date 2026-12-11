pub const MAX_LISTENER_BACKOFF_STEPS: usize = 8;
pub const MAX_LISTENER_RETRY_DELAY_MS: u64 = 60_000;
pub const MAX_LISTENER_EFFECTS_PER_EVENT: usize = 8;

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

id_type!(ListenerEndpointGeneration);
id_type!(ListenerBindAttemptId);
id_type!(ListenerTimerToken);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ListenerRoute {
    Wired,
    Wireless,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ListenerPhase {
    Stopped,
    Binding,
    Listening,
    WaitingRetry,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ListenerStatus {
    AppStarted,
    AppStopped,
    Binding,
    Listening,
    RetryScheduled,
    EndpointUnavailable,
    RouteStopped,
    IdentifierSpaceExhausted,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ListenerEvent {
    AppStarted,
    AppStopped,
    WirelessEndpointAvailable {
        generation: ListenerEndpointGeneration,
    },
    WirelessEndpointChanged {
        generation: ListenerEndpointGeneration,
    },
    WirelessEndpointUnavailable {
        generation: ListenerEndpointGeneration,
    },
    BindSucceeded {
        route: ListenerRoute,
        attempt: ListenerBindAttemptId,
    },
    BindFailed {
        route: ListenerRoute,
        attempt: ListenerBindAttemptId,
    },
    TimerFired {
        route: ListenerRoute,
        token: ListenerTimerToken,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ListenerLifecycleConfigError {
    EmptyBackoff,
    TooManyBackoffSteps { requested: usize, maximum: usize },
    InvalidRetryDelay { index: usize },
    BackoffNotMonotonic { index: usize },
    InvalidOperationSeed,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ListenerLifecycleConfig {
    pub(super) wired_enabled: bool,
    pub(super) retry_delays_ms: [u64; MAX_LISTENER_BACKOFF_STEPS],
    pub(super) retry_delay_count: usize,
}

impl ListenerLifecycleConfig {
    pub fn new(
        wired_enabled: bool,
        retry_delays_ms: &[u64],
    ) -> Result<Self, ListenerLifecycleConfigError> {
        if retry_delays_ms.is_empty() {
            return Err(ListenerLifecycleConfigError::EmptyBackoff);
        }
        if retry_delays_ms.len() > MAX_LISTENER_BACKOFF_STEPS {
            return Err(ListenerLifecycleConfigError::TooManyBackoffSteps {
                requested: retry_delays_ms.len(),
                maximum: MAX_LISTENER_BACKOFF_STEPS,
            });
        }
        for (index, delay) in retry_delays_ms.iter().copied().enumerate() {
            if delay == 0 || delay > MAX_LISTENER_RETRY_DELAY_MS {
                return Err(ListenerLifecycleConfigError::InvalidRetryDelay { index });
            }
            if index > 0 && delay < retry_delays_ms[index - 1] {
                return Err(ListenerLifecycleConfigError::BackoffNotMonotonic { index });
            }
        }

        let mut bounded = [0_u64; MAX_LISTENER_BACKOFF_STEPS];
        bounded[..retry_delays_ms.len()].copy_from_slice(retry_delays_ms);
        Ok(Self {
            wired_enabled,
            retry_delays_ms: bounded,
            retry_delay_count: retry_delays_ms.len(),
        })
    }

    pub const fn wired_enabled(self) -> bool {
        self.wired_enabled
    }

    pub(super) fn retry_delay(self, step: usize) -> u64 {
        let index = step.min(self.retry_delay_count.saturating_sub(1));
        self.retry_delays_ms[index]
    }
}

impl Default for ListenerLifecycleConfig {
    fn default() -> Self {
        Self {
            wired_enabled: true,
            retry_delays_ms: [1_000, 2_000, 5_000, 10_000, 10_000, 10_000, 10_000, 10_000],
            retry_delay_count: MAX_LISTENER_BACKOFF_STEPS,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ListenerRouteSnapshot {
    pub phase: ListenerPhase,
    pub endpoint_generation: Option<ListenerEndpointGeneration>,
    pub attempt: Option<ListenerBindAttemptId>,
    pub retry_timer: Option<ListenerTimerToken>,
    pub backoff_step: usize,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ListenerLifecycleSnapshot {
    pub running: bool,
    pub wired_enabled: bool,
    pub wireless_observation_generation: ListenerEndpointGeneration,
    pub wireless_endpoint_generation: Option<ListenerEndpointGeneration>,
    pub wired: ListenerRouteSnapshot,
    pub wireless: ListenerRouteSnapshot,
    pub next_operation_id: u64,
}
