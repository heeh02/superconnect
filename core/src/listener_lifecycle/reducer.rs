use super::effects::ListenerEffect;
use super::types::*;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum BindPhase {
    Binding,
    Listening,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct BindAttempt {
    pub(super) id: ListenerBindAttemptId,
    pub(super) endpoint: Option<ListenerEndpointGeneration>,
    pub(super) phase: BindPhase,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct RetryWait {
    pub(super) token: ListenerTimerToken,
    pub(super) endpoint: Option<ListenerEndpointGeneration>,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(super) struct RouteState {
    pub(super) attempt: Option<BindAttempt>,
    pub(super) retry: Option<RetryWait>,
    pub(super) backoff_step: usize,
}

/// Deterministic single-owner receiver-listener reducer.
#[derive(Debug, PartialEq, Eq)]
pub struct ScListenerLifecycle {
    pub(super) config: ListenerLifecycleConfig,
    pub(super) running: bool,
    pub(super) wireless_observation: ListenerEndpointGeneration,
    pub(super) wireless_endpoint: Option<ListenerEndpointGeneration>,
    pub(super) wired: RouteState,
    pub(super) wireless: RouteState,
    pub(super) next_operation_id: u64,
}

impl ScListenerLifecycle {
    pub fn new(config: ListenerLifecycleConfig) -> Self {
        Self::from_seed(config, 1)
    }

    pub fn with_operation_seed(
        config: ListenerLifecycleConfig,
        first_operation_id: u64,
    ) -> Result<Self, ListenerLifecycleConfigError> {
        if first_operation_id == 0 {
            return Err(ListenerLifecycleConfigError::InvalidOperationSeed);
        }
        Ok(Self::from_seed(config, first_operation_id))
    }

    fn from_seed(config: ListenerLifecycleConfig, first_operation_id: u64) -> Self {
        Self {
            config,
            running: false,
            wireless_observation: ListenerEndpointGeneration::INVALID,
            wireless_endpoint: None,
            wired: RouteState::default(),
            wireless: RouteState::default(),
            next_operation_id: first_operation_id,
        }
    }

    pub fn apply(&mut self, event: ListenerEvent) -> Vec<ListenerEffect> {
        let effects = match event {
            ListenerEvent::AppStarted => self.app_started(),
            ListenerEvent::AppStopped => self.app_stopped(),
            ListenerEvent::WirelessEndpointAvailable { generation }
            | ListenerEvent::WirelessEndpointChanged { generation } => {
                self.observe_wireless_endpoint(generation)
            }
            ListenerEvent::WirelessEndpointUnavailable { generation } => {
                self.wireless_endpoint_unavailable(generation)
            }
            ListenerEvent::BindSucceeded { route, attempt } => self.bind_succeeded(route, attempt),
            ListenerEvent::BindFailed { route, attempt } => self.bind_failed(route, attempt),
            ListenerEvent::TimerFired { route, token } => self.timer_fired(route, token),
        };
        debug_assert!(effects.len() <= MAX_LISTENER_EFFECTS_PER_EVENT);
        debug_assert!(self.invariants_hold());
        effects
    }

    pub const fn snapshot(&self) -> ListenerLifecycleSnapshot {
        ListenerLifecycleSnapshot {
            running: self.running,
            wired_enabled: self.config.wired_enabled,
            wireless_observation_generation: self.wireless_observation,
            wireless_endpoint_generation: self.wireless_endpoint,
            wired: Self::route_snapshot(self.wired, None),
            wireless: Self::route_snapshot(self.wireless, self.wireless_endpoint),
            next_operation_id: self.next_operation_id,
        }
    }

    pub(super) const fn route_snapshot(
        state: RouteState,
        endpoint: Option<ListenerEndpointGeneration>,
    ) -> ListenerRouteSnapshot {
        let phase = match (state.attempt, state.retry) {
            (Some(attempt), None) => match attempt.phase {
                BindPhase::Binding => ListenerPhase::Binding,
                BindPhase::Listening => ListenerPhase::Listening,
            },
            (None, Some(_)) => ListenerPhase::WaitingRetry,
            _ => ListenerPhase::Stopped,
        };
        ListenerRouteSnapshot {
            phase,
            endpoint_generation: endpoint,
            attempt: match state.attempt {
                Some(attempt) => Some(attempt.id),
                None => None,
            },
            retry_timer: match state.retry {
                Some(retry) => Some(retry.token),
                None => None,
            },
            backoff_step: state.backoff_step,
        }
    }

    pub(super) fn route_is_desired(&self, route: ListenerRoute) -> bool {
        self.running
            && match route {
                ListenerRoute::Wired => self.config.wired_enabled,
                ListenerRoute::Wireless => self.wireless_endpoint.is_some(),
            }
    }

    pub(super) fn desired_endpoint(
        &self,
        route: ListenerRoute,
    ) -> Option<ListenerEndpointGeneration> {
        match route {
            ListenerRoute::Wired => None,
            ListenerRoute::Wireless => self.wireless_endpoint,
        }
    }

    pub(super) fn endpoint_is_desired(
        &self,
        route: ListenerRoute,
        endpoint: Option<ListenerEndpointGeneration>,
    ) -> bool {
        self.route_is_desired(route) && endpoint == self.desired_endpoint(route)
    }

    pub(super) const fn route_state(&self, route: ListenerRoute) -> &RouteState {
        match route {
            ListenerRoute::Wired => &self.wired,
            ListenerRoute::Wireless => &self.wireless,
        }
    }

    pub(super) fn route_state_mut(&mut self, route: ListenerRoute) -> &mut RouteState {
        match route {
            ListenerRoute::Wired => &mut self.wired,
            ListenerRoute::Wireless => &mut self.wireless,
        }
    }

    pub(super) fn allocate_operation_id(&mut self) -> Option<u64> {
        if self.next_operation_id == 0 {
            return None;
        }
        let value = self.next_operation_id;
        self.next_operation_id = self.next_operation_id.checked_add(1).unwrap_or(0);
        Some(value)
    }

    pub(super) fn status(
        route: Option<ListenerRoute>,
        status: ListenerStatus,
        endpoint_generation: Option<ListenerEndpointGeneration>,
        attempt: Option<ListenerBindAttemptId>,
        retry_token: Option<ListenerTimerToken>,
        delay_ms: u64,
        backoff_step: usize,
    ) -> ListenerEffect {
        ListenerEffect::Status {
            route,
            status,
            endpoint_generation,
            attempt,
            retry_token,
            delay_ms,
            backoff_step,
        }
    }

    fn invariants_hold(&self) -> bool {
        let route_valid = |state: RouteState, desired: bool, endpoint| {
            !(state.attempt.is_some() && state.retry.is_some())
                && state
                    .attempt
                    .is_none_or(|attempt| attempt.endpoint == endpoint && desired)
                && state
                    .retry
                    .is_none_or(|retry| retry.endpoint == endpoint && desired)
                && state.backoff_step <= self.config.retry_delay_count
        };
        (self.running
            || self.wired.attempt.is_none()
                && self.wired.retry.is_none()
                && self.wireless.attempt.is_none()
                && self.wireless.retry.is_none())
            && route_valid(self.wired, self.running && self.config.wired_enabled, None)
            && route_valid(
                self.wireless,
                self.running && self.wireless_endpoint.is_some(),
                self.wireless_endpoint,
            )
    }
}
