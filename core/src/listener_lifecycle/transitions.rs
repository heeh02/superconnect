use super::effects::ListenerEffect;
use super::reducer::{BindAttempt, BindPhase, RetryWait, ScListenerLifecycle};
use super::types::*;

impl ScListenerLifecycle {
    pub(super) fn app_started(&mut self) -> Vec<ListenerEffect> {
        if self.running {
            return Vec::new();
        }
        self.running = true;
        let mut effects = vec![Self::status(
            None,
            ListenerStatus::AppStarted,
            None,
            None,
            None,
            0,
            0,
        )];
        if self.config.wired_enabled {
            effects.extend(self.start_route(ListenerRoute::Wired));
        }
        if self.wireless_endpoint.is_some() {
            effects.extend(self.start_route(ListenerRoute::Wireless));
        } else {
            effects.push(Self::route_status(
                ListenerRoute::Wireless,
                ListenerStatus::EndpointUnavailable,
            ));
        }
        effects
    }

    pub(super) fn app_stopped(&mut self) -> Vec<ListenerEffect> {
        if !self.running {
            return Vec::new();
        }
        self.running = false;
        let mut effects = self.stop_route(ListenerRoute::Wireless);
        effects.push(Self::route_status(
            ListenerRoute::Wireless,
            ListenerStatus::RouteStopped,
        ));
        effects.extend(self.stop_route(ListenerRoute::Wired));
        if self.config.wired_enabled {
            effects.push(Self::route_status(
                ListenerRoute::Wired,
                ListenerStatus::RouteStopped,
            ));
        }
        effects.push(Self::status(
            None,
            ListenerStatus::AppStopped,
            None,
            None,
            None,
            0,
            0,
        ));
        effects
    }

    pub(super) fn observe_wireless_endpoint(
        &mut self,
        generation: ListenerEndpointGeneration,
    ) -> Vec<ListenerEffect> {
        if generation == ListenerEndpointGeneration::INVALID
            || generation <= self.wireless_observation
        {
            return Vec::new();
        }
        self.wireless_observation = generation;
        self.wireless_endpoint = Some(generation);
        self.wireless.backoff_step = 0;
        if !self.running {
            return Vec::new();
        }
        let mut effects = self.stop_route(ListenerRoute::Wireless);
        effects.extend(self.start_route(ListenerRoute::Wireless));
        effects
    }

    pub(super) fn wireless_endpoint_unavailable(
        &mut self,
        generation: ListenerEndpointGeneration,
    ) -> Vec<ListenerEffect> {
        if generation == ListenerEndpointGeneration::INVALID
            || generation <= self.wireless_observation
        {
            return Vec::new();
        }
        self.wireless_observation = generation;
        self.wireless_endpoint = None;
        self.wireless.backoff_step = 0;
        if !self.running {
            return Vec::new();
        }
        let mut effects = self.stop_route(ListenerRoute::Wireless);
        effects.push(Self::route_status(
            ListenerRoute::Wireless,
            ListenerStatus::EndpointUnavailable,
        ));
        effects
    }

    pub(super) fn bind_succeeded(
        &mut self,
        route: ListenerRoute,
        attempt: ListenerBindAttemptId,
    ) -> Vec<ListenerEffect> {
        if attempt == ListenerBindAttemptId::INVALID || !self.running {
            return Vec::new();
        }
        let state = self.route_state_mut(route);
        let Some(current) = state.attempt.as_mut() else {
            return Vec::new();
        };
        if current.id != attempt || current.phase != BindPhase::Binding {
            return Vec::new();
        }
        current.phase = BindPhase::Listening;
        let endpoint = current.endpoint;
        state.backoff_step = 0;
        vec![Self::status(
            Some(route),
            ListenerStatus::Listening,
            endpoint,
            Some(attempt),
            None,
            0,
            0,
        )]
    }

    pub(super) fn bind_failed(
        &mut self,
        route: ListenerRoute,
        attempt: ListenerBindAttemptId,
    ) -> Vec<ListenerEffect> {
        if attempt == ListenerBindAttemptId::INVALID || !self.running {
            return Vec::new();
        }
        let state = self.route_state_mut(route);
        let Some(current) = state.attempt else {
            return Vec::new();
        };
        if current.id != attempt {
            return Vec::new();
        }
        state.attempt = None;
        if !self.endpoint_is_desired(route, current.endpoint) {
            return Vec::new();
        }
        self.schedule_retry(route, current.endpoint)
    }

    pub(super) fn timer_fired(
        &mut self,
        route: ListenerRoute,
        token: ListenerTimerToken,
    ) -> Vec<ListenerEffect> {
        if token == ListenerTimerToken::INVALID || !self.running {
            return Vec::new();
        }
        let state = self.route_state_mut(route);
        let Some(waiting) = state.retry else {
            return Vec::new();
        };
        if waiting.token != token {
            return Vec::new();
        }
        state.retry = None;
        if !self.endpoint_is_desired(route, waiting.endpoint) {
            return Vec::new();
        }
        self.start_route(route)
    }

    fn start_route(&mut self, route: ListenerRoute) -> Vec<ListenerEffect> {
        let endpoint = self.desired_endpoint(route);
        if !self.route_is_desired(route) {
            return Vec::new();
        }
        let step = self.route_state(route).backoff_step;
        let Some(raw_id) = self.allocate_operation_id() else {
            return vec![Self::status(
                Some(route),
                ListenerStatus::IdentifierSpaceExhausted,
                endpoint,
                None,
                None,
                0,
                step,
            )];
        };
        let attempt = ListenerBindAttemptId::new(raw_id);
        self.route_state_mut(route).attempt = Some(BindAttempt {
            id: attempt,
            endpoint,
            phase: BindPhase::Binding,
        });
        vec![
            ListenerEffect::StartListener {
                route,
                endpoint_generation: endpoint,
                attempt,
            },
            Self::status(
                Some(route),
                ListenerStatus::Binding,
                endpoint,
                Some(attempt),
                None,
                0,
                step,
            ),
        ]
    }

    fn schedule_retry(
        &mut self,
        route: ListenerRoute,
        endpoint: Option<ListenerEndpointGeneration>,
    ) -> Vec<ListenerEffect> {
        let step = self.route_state(route).backoff_step;
        let delay_ms = self.config.retry_delay(step);
        let Some(raw_id) = self.allocate_operation_id() else {
            return vec![Self::status(
                Some(route),
                ListenerStatus::IdentifierSpaceExhausted,
                endpoint,
                None,
                None,
                0,
                step,
            )];
        };
        let token = ListenerTimerToken::new(raw_id);
        let next_step = (step + 1).min(self.config.retry_delay_count);
        let state = self.route_state_mut(route);
        state.retry = Some(RetryWait { token, endpoint });
        state.backoff_step = next_step;
        vec![
            ListenerEffect::ArmTimer {
                route,
                token,
                delay_ms,
            },
            Self::status(
                Some(route),
                ListenerStatus::RetryScheduled,
                endpoint,
                None,
                Some(token),
                delay_ms,
                next_step,
            ),
        ]
    }

    fn stop_route(&mut self, route: ListenerRoute) -> Vec<ListenerEffect> {
        let state = self.route_state_mut(route);
        let retry = state.retry.take();
        let attempt = state.attempt.take();
        state.backoff_step = 0;
        let mut effects = Vec::new();
        if let Some(waiting) = retry {
            effects.push(ListenerEffect::CancelTimer {
                route,
                token: waiting.token,
            });
        }
        if let Some(current) = attempt {
            effects.push(ListenerEffect::StopListener {
                route,
                attempt: current.id,
            });
        }
        effects
    }

    fn route_status(route: ListenerRoute, status: ListenerStatus) -> ListenerEffect {
        Self::status(Some(route), status, None, None, None, 0, 0)
    }
}
