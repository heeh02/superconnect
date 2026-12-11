use std::mem::size_of;

use crate::listener_lifecycle::{
    ListenerBindAttemptId, ListenerEndpointGeneration, ListenerTimerToken,
};
use crate::listener_lifecycle::{
    ListenerEffect, ListenerEvent, ListenerPhase, ListenerRoute, ListenerStatus,
};

use super::super::SC_API_VERSION_V1;
use super::schema::*;

fn route(value: u32) -> Option<ListenerRoute> {
    match value {
        SC_LISTENER_ROUTE_WIRED => Some(ListenerRoute::Wired),
        SC_LISTENER_ROUTE_WIRELESS => Some(ListenerRoute::Wireless),
        _ => None,
    }
}

fn fields_are_zero(event: &ScListenerLifecycleEventV1) -> bool {
    event.endpoint_generation == 0 && event.attempt_id == 0 && event.timer_token == 0
}

pub(super) fn event_from_ffi(event: ScListenerLifecycleEventV1) -> Option<ListenerEvent> {
    if event.reserved != 0 {
        return None;
    }
    match event.event_type {
        SC_LISTENER_EVENT_APP_STARTED
            if event.route == SC_LISTENER_ROUTE_NONE && fields_are_zero(&event) =>
        {
            Some(ListenerEvent::AppStarted)
        }
        SC_LISTENER_EVENT_APP_STOPPED
            if event.route == SC_LISTENER_ROUTE_NONE && fields_are_zero(&event) =>
        {
            Some(ListenerEvent::AppStopped)
        }
        SC_LISTENER_EVENT_WIRELESS_ENDPOINT_AVAILABLE
            if event.route == SC_LISTENER_ROUTE_WIRELESS
                && event.endpoint_generation != 0
                && event.attempt_id == 0
                && event.timer_token == 0 =>
        {
            Some(ListenerEvent::WirelessEndpointAvailable {
                generation: ListenerEndpointGeneration::new(event.endpoint_generation),
            })
        }
        SC_LISTENER_EVENT_WIRELESS_ENDPOINT_CHANGED
            if event.route == SC_LISTENER_ROUTE_WIRELESS
                && event.endpoint_generation != 0
                && event.attempt_id == 0
                && event.timer_token == 0 =>
        {
            Some(ListenerEvent::WirelessEndpointChanged {
                generation: ListenerEndpointGeneration::new(event.endpoint_generation),
            })
        }
        SC_LISTENER_EVENT_WIRELESS_ENDPOINT_UNAVAILABLE
            if event.route == SC_LISTENER_ROUTE_WIRELESS
                && event.endpoint_generation != 0
                && event.attempt_id == 0
                && event.timer_token == 0 =>
        {
            Some(ListenerEvent::WirelessEndpointUnavailable {
                generation: ListenerEndpointGeneration::new(event.endpoint_generation),
            })
        }
        SC_LISTENER_EVENT_BIND_SUCCEEDED
            if route(event.route).is_some()
                && event.endpoint_generation == 0
                && event.attempt_id != 0
                && event.timer_token == 0 =>
        {
            Some(ListenerEvent::BindSucceeded {
                route: route(event.route)?,
                attempt: ListenerBindAttemptId::new(event.attempt_id),
            })
        }
        SC_LISTENER_EVENT_BIND_FAILED
            if route(event.route).is_some()
                && event.endpoint_generation == 0
                && event.attempt_id != 0
                && event.timer_token == 0 =>
        {
            Some(ListenerEvent::BindFailed {
                route: route(event.route)?,
                attempt: ListenerBindAttemptId::new(event.attempt_id),
            })
        }
        SC_LISTENER_EVENT_TIMER_FIRED
            if route(event.route).is_some()
                && event.endpoint_generation == 0
                && event.attempt_id == 0
                && event.timer_token != 0 =>
        {
            Some(ListenerEvent::TimerFired {
                route: route(event.route)?,
                token: ListenerTimerToken::new(event.timer_token),
            })
        }
        _ => None,
    }
}

fn route_value(route: Option<ListenerRoute>) -> u32 {
    match route {
        None => SC_LISTENER_ROUTE_NONE,
        Some(ListenerRoute::Wired) => SC_LISTENER_ROUTE_WIRED,
        Some(ListenerRoute::Wireless) => SC_LISTENER_ROUTE_WIRELESS,
    }
}

fn status_value(status: ListenerStatus) -> u32 {
    match status {
        ListenerStatus::AppStarted => SC_LISTENER_STATUS_APP_STARTED,
        ListenerStatus::AppStopped => SC_LISTENER_STATUS_APP_STOPPED,
        ListenerStatus::Binding => SC_LISTENER_STATUS_BINDING,
        ListenerStatus::Listening => SC_LISTENER_STATUS_LISTENING,
        ListenerStatus::RetryScheduled => SC_LISTENER_STATUS_RETRY_SCHEDULED,
        ListenerStatus::EndpointUnavailable => SC_LISTENER_STATUS_ENDPOINT_UNAVAILABLE,
        ListenerStatus::RouteStopped => SC_LISTENER_STATUS_ROUTE_STOPPED,
        ListenerStatus::IdentifierSpaceExhausted => SC_LISTENER_STATUS_IDENTIFIER_SPACE_EXHAUSTED,
    }
}

fn blank_effect(effect_type: u32, route: Option<ListenerRoute>) -> ScListenerLifecycleEffectV1 {
    ScListenerLifecycleEffectV1 {
        struct_size: size_of::<ScListenerLifecycleEffectV1>() as u32,
        api_version: SC_API_VERSION_V1,
        effect_type,
        route: route_value(route),
        status: 0,
        backoff_step: 0,
        endpoint_generation: 0,
        attempt_id: 0,
        timer_token: 0,
        delay_ms: 0,
        reserved: 0,
    }
}

pub(super) fn effect_to_ffi(effect: ListenerEffect) -> ScListenerLifecycleEffectV1 {
    match effect {
        ListenerEffect::StartListener {
            route,
            endpoint_generation,
            attempt,
        } => {
            let mut output = blank_effect(SC_LISTENER_EFFECT_START_LISTENER, Some(route));
            output.endpoint_generation = endpoint_generation.map_or(0, |value| value.get());
            output.attempt_id = attempt.get();
            output
        }
        ListenerEffect::StopListener { route, attempt } => {
            let mut output = blank_effect(SC_LISTENER_EFFECT_STOP_LISTENER, Some(route));
            output.attempt_id = attempt.get();
            output
        }
        ListenerEffect::ArmTimer {
            route,
            token,
            delay_ms,
        } => {
            let mut output = blank_effect(SC_LISTENER_EFFECT_ARM_TIMER, Some(route));
            output.timer_token = token.get();
            output.delay_ms = delay_ms;
            output
        }
        ListenerEffect::CancelTimer { route, token } => {
            let mut output = blank_effect(SC_LISTENER_EFFECT_CANCEL_TIMER, Some(route));
            output.timer_token = token.get();
            output
        }
        ListenerEffect::Status {
            route,
            status,
            endpoint_generation,
            attempt,
            retry_token,
            delay_ms,
            backoff_step,
        } => {
            let mut output = blank_effect(SC_LISTENER_EFFECT_STATUS, route);
            output.status = status_value(status);
            output.endpoint_generation = endpoint_generation.map_or(0, |value| value.get());
            output.attempt_id = attempt.map_or(0, |value| value.get());
            output.timer_token = retry_token.map_or(0, |value| value.get());
            output.delay_ms = delay_ms;
            output.backoff_step = backoff_step as u32;
            output
        }
    }
}

pub(super) fn phase_value(phase: ListenerPhase) -> u32 {
    match phase {
        ListenerPhase::Stopped => SC_LISTENER_PHASE_STOPPED,
        ListenerPhase::Binding => SC_LISTENER_PHASE_BINDING,
        ListenerPhase::Listening => SC_LISTENER_PHASE_LISTENING,
        ListenerPhase::WaitingRetry => SC_LISTENER_PHASE_WAITING_RETRY,
    }
}
