use std::mem::size_of;

use crate::connection_recovery::{
    ConnectionEffect, ConnectionEvent, ConnectionFailure, DialAttemptId, DiscoveryGeneration,
    DriverRoute, EndpointId, PathGeneration, PathState, RecoveryPhase, RecoveryReason,
    SessionGeneration, TerminalReason, TimerKind, TimerToken,
};

use super::super::SC_API_VERSION_V1;
use super::schema::*;

fn nonzero_only(value: u64, others: &[u64]) -> bool {
    value != 0 && others.iter().all(|other| *other == 0)
}

fn all_zero(values: &[u64]) -> bool {
    values.iter().all(|value| *value == 0)
}

fn path_state(value: u32) -> Option<PathState> {
    match value {
        SC_CONNECTION_PATH_UNAVAILABLE => Some(PathState::Unavailable),
        SC_CONNECTION_PATH_AVAILABLE_PREFERRED_ONLY => Some(PathState::Available {
            default_route_ready: false,
        }),
        SC_CONNECTION_PATH_AVAILABLE_WITH_DEFAULT => Some(PathState::Available {
            default_route_ready: true,
        }),
        _ => None,
    }
}

fn failure(value: u32) -> Option<ConnectionFailure> {
    match value {
        SC_CONNECTION_FAILURE_NETWORK_DOWN => Some(ConnectionFailure::NetworkDown),
        SC_CONNECTION_FAILURE_NETWORK_UNREACHABLE => Some(ConnectionFailure::NetworkUnreachable),
        SC_CONNECTION_FAILURE_PATH_LOST => Some(ConnectionFailure::PathLost),
        SC_CONNECTION_FAILURE_ADDRESS_CHANGED => Some(ConnectionFailure::AddressChanged),
        SC_CONNECTION_FAILURE_TIMEOUT => Some(ConnectionFailure::Timeout),
        SC_CONNECTION_FAILURE_AUTHENTICATION_REJECTED => {
            Some(ConnectionFailure::AuthenticationRejected)
        }
        SC_CONNECTION_FAILURE_PROTOCOL_INCOMPATIBLE => {
            Some(ConnectionFailure::ProtocolIncompatible)
        }
        SC_CONNECTION_FAILURE_USER_CANCELLED => Some(ConnectionFailure::UserCancelled),
        _ => None,
    }
}

pub(super) fn event_from_ffi(event: ScConnectionRecoveryEventV1) -> Option<ConnectionEvent> {
    if event.reserved != 0 {
        return None;
    }
    let ids = [
        event.generation,
        event.endpoint_id,
        event.attempt_id,
        event.timer_token,
        event.session_generation,
    ];
    match event.event_type {
        SC_CONNECTION_EVENT_START if event.value == 0 && all_zero(&ids) => {
            Some(ConnectionEvent::Start)
        }
        SC_CONNECTION_EVENT_PATH_CHANGED
            if event.generation != 0
                && all_zero(&ids[1..])
                && path_state(event.value).is_some() =>
        {
            Some(ConnectionEvent::PathChanged {
                generation: PathGeneration::new(event.generation),
                state: path_state(event.value)?,
            })
        }
        SC_CONNECTION_EVENT_ENDPOINT_OBSERVED
            if event.value == 0
                && event.generation != 0
                && event.endpoint_id != 0
                && all_zero(&ids[2..]) =>
        {
            Some(ConnectionEvent::EndpointObserved {
                generation: DiscoveryGeneration::new(event.generation),
                endpoint: EndpointId::new(event.endpoint_id),
            })
        }
        SC_CONNECTION_EVENT_DISCOVERY_UNAVAILABLE
            if event.value == 0 && nonzero_only(event.generation, &ids[1..]) =>
        {
            Some(ConnectionEvent::DiscoveryUnavailable {
                generation: DiscoveryGeneration::new(event.generation),
            })
        }
        SC_CONNECTION_EVENT_DIAL_STARTED
            if event.value == 0
                && event.attempt_id != 0
                && all_zero(&[
                    event.generation,
                    event.endpoint_id,
                    event.timer_token,
                    event.session_generation,
                ]) =>
        {
            Some(ConnectionEvent::DialStarted {
                attempt: DialAttemptId::new(event.attempt_id),
            })
        }
        SC_CONNECTION_EVENT_DIAL_FAILED
            if event.attempt_id != 0
                && failure(event.value).is_some()
                && all_zero(&[
                    event.generation,
                    event.endpoint_id,
                    event.timer_token,
                    event.session_generation,
                ]) =>
        {
            Some(ConnectionEvent::DialFailed {
                attempt: DialAttemptId::new(event.attempt_id),
                failure: failure(event.value)?,
            })
        }
        SC_CONNECTION_EVENT_DIAL_SUCCEEDED
            if event.value == 0
                && event.attempt_id != 0
                && all_zero(&[
                    event.generation,
                    event.endpoint_id,
                    event.timer_token,
                    event.session_generation,
                ]) =>
        {
            Some(ConnectionEvent::DialSucceeded {
                attempt: DialAttemptId::new(event.attempt_id),
            })
        }
        SC_CONNECTION_EVENT_TIMER_FIRED
            if event.value == 0
                && event.timer_token != 0
                && all_zero(&[
                    event.generation,
                    event.endpoint_id,
                    event.attempt_id,
                    event.session_generation,
                ]) =>
        {
            Some(ConnectionEvent::TimerFired {
                token: TimerToken::new(event.timer_token),
            })
        }
        SC_CONNECTION_EVENT_HEARTBEAT_EXPIRED
            if event.value == 0 && event.session_generation != 0 && all_zero(&ids[..4]) =>
        {
            Some(ConnectionEvent::HeartbeatExpired {
                session: SessionGeneration::new(event.session_generation),
            })
        }
        SC_CONNECTION_EVENT_CONNECTION_LOST
            if event.session_generation != 0
                && failure(event.value).is_some()
                && all_zero(&ids[..4]) =>
        {
            Some(ConnectionEvent::ConnectionLost {
                session: SessionGeneration::new(event.session_generation),
                failure: failure(event.value)?,
            })
        }
        SC_CONNECTION_EVENT_USER_DISCONNECTED if event.value == 0 && all_zero(&ids) => {
            Some(ConnectionEvent::UserDisconnected)
        }
        _ => None,
    }
}

fn route_value(route: DriverRoute) -> u32 {
    match route {
        DriverRoute::PreferredInterface => SC_CONNECTION_ROUTE_PREFERRED,
        DriverRoute::DefaultRoute => SC_CONNECTION_ROUTE_DEFAULT,
    }
}

fn timer_value(kind: TimerKind) -> u32 {
    match kind {
        TimerKind::Retry => SC_CONNECTION_TIMER_RETRY,
        TimerKind::RecoveryWindow => SC_CONNECTION_TIMER_RECOVERY_WINDOW,
    }
}

fn recovery_reason_value(reason: RecoveryReason) -> u32 {
    match reason {
        RecoveryReason::InitialConnect => SC_CONNECTION_REASON_INITIAL_CONNECT,
        RecoveryReason::PathUnavailable => SC_CONNECTION_REASON_PATH_UNAVAILABLE,
        RecoveryReason::PathRestored => SC_CONNECTION_REASON_PATH_RESTORED,
        RecoveryReason::NetworkDown => SC_CONNECTION_REASON_NETWORK_DOWN,
        RecoveryReason::NetworkUnreachable => SC_CONNECTION_REASON_NETWORK_UNREACHABLE,
        RecoveryReason::PathLost => SC_CONNECTION_REASON_PATH_LOST,
        RecoveryReason::AddressChanged => SC_CONNECTION_REASON_ADDRESS_CHANGED,
        RecoveryReason::Timeout => SC_CONNECTION_REASON_TIMEOUT,
        RecoveryReason::HeartbeatExpired => SC_CONNECTION_REASON_HEARTBEAT_EXPIRED,
    }
}

fn terminal_reason_value(reason: TerminalReason) -> u32 {
    match reason {
        TerminalReason::AuthenticationRejected => SC_CONNECTION_TERMINAL_AUTHENTICATION_REJECTED,
        TerminalReason::ProtocolIncompatible => SC_CONNECTION_TERMINAL_PROTOCOL_INCOMPATIBLE,
        TerminalReason::UserCancelled => SC_CONNECTION_TERMINAL_USER_CANCELLED,
        TerminalReason::RecoveryWindowExpired => SC_CONNECTION_TERMINAL_RECOVERY_WINDOW_EXPIRED,
        TerminalReason::IdentifierSpaceExhausted => {
            SC_CONNECTION_TERMINAL_IDENTIFIER_SPACE_EXHAUSTED
        }
    }
}

fn blank_effect(effect_type: u32) -> ScConnectionRecoveryEffectV1 {
    ScConnectionRecoveryEffectV1 {
        struct_size: size_of::<ScConnectionRecoveryEffectV1>() as u32,
        api_version: SC_API_VERSION_V1,
        effect_type,
        value: 0,
        generation: 0,
        endpoint_id: 0,
        attempt_id: 0,
        timer_token: 0,
        session_generation: 0,
        delay_ms: 0,
        reserved: 0,
    }
}

pub(super) fn effect_to_ffi(effect: ConnectionEffect) -> ScConnectionRecoveryEffectV1 {
    match effect {
        ConnectionEffect::RefreshDiscovery { generation } => {
            let mut output = blank_effect(SC_CONNECTION_EFFECT_REFRESH_DISCOVERY);
            output.generation = generation.get();
            output
        }
        ConnectionEffect::WaitForPath { after_generation } => {
            let mut output = blank_effect(SC_CONNECTION_EFFECT_WAIT_FOR_PATH);
            output.generation = after_generation.get();
            output
        }
        ConnectionEffect::Dial {
            attempt,
            endpoint,
            route,
        } => {
            let mut output = blank_effect(SC_CONNECTION_EFFECT_DIAL);
            output.attempt_id = attempt.get();
            output.endpoint_id = endpoint.get();
            output.value = route_value(route);
            output
        }
        ConnectionEffect::CancelAttempt { attempt } => {
            let mut output = blank_effect(SC_CONNECTION_EFFECT_CANCEL_ATTEMPT);
            output.attempt_id = attempt.get();
            output
        }
        ConnectionEffect::ArmTimer {
            token,
            kind,
            delay_ms,
        } => {
            let mut output = blank_effect(SC_CONNECTION_EFFECT_ARM_TIMER);
            output.timer_token = token.get();
            output.value = timer_value(kind);
            output.delay_ms = delay_ms;
            output
        }
        ConnectionEffect::CancelTimer { token } => {
            let mut output = blank_effect(SC_CONNECTION_EFFECT_CANCEL_TIMER);
            output.timer_token = token.get();
            output
        }
        ConnectionEffect::CloseSession { session } => {
            let mut output = blank_effect(SC_CONNECTION_EFFECT_CLOSE_SESSION);
            output.session_generation = session.get();
            output
        }
        ConnectionEffect::NotifyRecovering { reason } => {
            let mut output = blank_effect(SC_CONNECTION_EFFECT_NOTIFY_RECOVERING);
            output.value = recovery_reason_value(reason);
            output
        }
        ConnectionEffect::NotifyConnected { session } => {
            let mut output = blank_effect(SC_CONNECTION_EFFECT_NOTIFY_CONNECTED);
            output.session_generation = session.get();
            output
        }
        ConnectionEffect::NotifyTerminal { reason } => {
            let mut output = blank_effect(SC_CONNECTION_EFFECT_NOTIFY_TERMINAL);
            output.value = terminal_reason_value(reason);
            output
        }
    }
}

pub(super) fn phase_value(phase: RecoveryPhase) -> u32 {
    match phase {
        RecoveryPhase::Idle => SC_CONNECTION_PHASE_IDLE,
        RecoveryPhase::Recovering => SC_CONNECTION_PHASE_RECOVERING,
        RecoveryPhase::Dialing => SC_CONNECTION_PHASE_DIALING,
        RecoveryPhase::Connected => SC_CONNECTION_PHASE_CONNECTED,
        RecoveryPhase::Terminal => SC_CONNECTION_PHASE_TERMINAL,
        RecoveryPhase::Cancelled => SC_CONNECTION_PHASE_CANCELLED,
    }
}

pub(super) fn path_value(path: Option<PathState>) -> u32 {
    match path {
        None => SC_CONNECTION_PATH_UNKNOWN,
        Some(PathState::Unavailable) => SC_CONNECTION_PATH_UNAVAILABLE,
        Some(PathState::Available {
            default_route_ready: false,
        }) => SC_CONNECTION_PATH_AVAILABLE_PREFERRED_ONLY,
        Some(PathState::Available {
            default_route_ready: true,
        }) => SC_CONNECTION_PATH_AVAILABLE_WITH_DEFAULT,
    }
}
