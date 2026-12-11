use crate::connection_recovery::{MAX_BACKOFF_STEPS, MAX_EFFECTS_PER_EVENT};

pub const SC_CONNECTION_MAX_BACKOFF_STEPS: u32 = MAX_BACKOFF_STEPS as u32;
pub const SC_CONNECTION_MAX_EFFECTS: u32 = MAX_EFFECTS_PER_EVENT as u32;

pub const SC_CONNECTION_EVENT_START: u32 = 1;
pub const SC_CONNECTION_EVENT_PATH_CHANGED: u32 = 2;
pub const SC_CONNECTION_EVENT_ENDPOINT_OBSERVED: u32 = 3;
pub const SC_CONNECTION_EVENT_DISCOVERY_UNAVAILABLE: u32 = 4;
pub const SC_CONNECTION_EVENT_DIAL_STARTED: u32 = 5;
pub const SC_CONNECTION_EVENT_DIAL_FAILED: u32 = 6;
pub const SC_CONNECTION_EVENT_DIAL_SUCCEEDED: u32 = 7;
pub const SC_CONNECTION_EVENT_TIMER_FIRED: u32 = 8;
pub const SC_CONNECTION_EVENT_HEARTBEAT_EXPIRED: u32 = 9;
pub const SC_CONNECTION_EVENT_CONNECTION_LOST: u32 = 10;
pub const SC_CONNECTION_EVENT_USER_DISCONNECTED: u32 = 11;

pub const SC_CONNECTION_EFFECT_REFRESH_DISCOVERY: u32 = 1;
pub const SC_CONNECTION_EFFECT_WAIT_FOR_PATH: u32 = 2;
pub const SC_CONNECTION_EFFECT_DIAL: u32 = 3;
pub const SC_CONNECTION_EFFECT_CANCEL_ATTEMPT: u32 = 4;
pub const SC_CONNECTION_EFFECT_ARM_TIMER: u32 = 5;
pub const SC_CONNECTION_EFFECT_CANCEL_TIMER: u32 = 6;
pub const SC_CONNECTION_EFFECT_CLOSE_SESSION: u32 = 7;
pub const SC_CONNECTION_EFFECT_NOTIFY_RECOVERING: u32 = 8;
pub const SC_CONNECTION_EFFECT_NOTIFY_CONNECTED: u32 = 9;
pub const SC_CONNECTION_EFFECT_NOTIFY_TERMINAL: u32 = 10;

pub const SC_CONNECTION_PATH_UNKNOWN: u32 = 0;
pub const SC_CONNECTION_PATH_UNAVAILABLE: u32 = 1;
pub const SC_CONNECTION_PATH_AVAILABLE_PREFERRED_ONLY: u32 = 2;
pub const SC_CONNECTION_PATH_AVAILABLE_WITH_DEFAULT: u32 = 3;

pub const SC_CONNECTION_ROUTE_PREFERRED: u32 = 1;
pub const SC_CONNECTION_ROUTE_DEFAULT: u32 = 2;

pub const SC_CONNECTION_FAILURE_NETWORK_DOWN: u32 = 1;
pub const SC_CONNECTION_FAILURE_NETWORK_UNREACHABLE: u32 = 2;
pub const SC_CONNECTION_FAILURE_PATH_LOST: u32 = 3;
pub const SC_CONNECTION_FAILURE_ADDRESS_CHANGED: u32 = 4;
pub const SC_CONNECTION_FAILURE_TIMEOUT: u32 = 5;
pub const SC_CONNECTION_FAILURE_AUTHENTICATION_REJECTED: u32 = 6;
pub const SC_CONNECTION_FAILURE_PROTOCOL_INCOMPATIBLE: u32 = 7;
pub const SC_CONNECTION_FAILURE_USER_CANCELLED: u32 = 8;

pub const SC_CONNECTION_REASON_INITIAL_CONNECT: u32 = 1;
pub const SC_CONNECTION_REASON_PATH_UNAVAILABLE: u32 = 2;
pub const SC_CONNECTION_REASON_PATH_RESTORED: u32 = 3;
pub const SC_CONNECTION_REASON_NETWORK_DOWN: u32 = 4;
pub const SC_CONNECTION_REASON_NETWORK_UNREACHABLE: u32 = 5;
pub const SC_CONNECTION_REASON_PATH_LOST: u32 = 6;
pub const SC_CONNECTION_REASON_ADDRESS_CHANGED: u32 = 7;
pub const SC_CONNECTION_REASON_TIMEOUT: u32 = 8;
pub const SC_CONNECTION_REASON_HEARTBEAT_EXPIRED: u32 = 9;

pub const SC_CONNECTION_TERMINAL_AUTHENTICATION_REJECTED: u32 = 1;
pub const SC_CONNECTION_TERMINAL_PROTOCOL_INCOMPATIBLE: u32 = 2;
pub const SC_CONNECTION_TERMINAL_USER_CANCELLED: u32 = 3;
pub const SC_CONNECTION_TERMINAL_RECOVERY_WINDOW_EXPIRED: u32 = 4;
pub const SC_CONNECTION_TERMINAL_IDENTIFIER_SPACE_EXHAUSTED: u32 = 5;

pub const SC_CONNECTION_TIMER_RETRY: u32 = 1;
pub const SC_CONNECTION_TIMER_RECOVERY_WINDOW: u32 = 2;

pub const SC_CONNECTION_PHASE_IDLE: u32 = 1;
pub const SC_CONNECTION_PHASE_RECOVERING: u32 = 2;
pub const SC_CONNECTION_PHASE_DIALING: u32 = 3;
pub const SC_CONNECTION_PHASE_CONNECTED: u32 = 4;
pub const SC_CONNECTION_PHASE_TERMINAL: u32 = 5;
pub const SC_CONNECTION_PHASE_CANCELLED: u32 = 6;

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScConnectionRecoveryConfigV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub retry_delay_count: u32,
    pub reserved: u32,
    pub recovery_window_ms: u64,
    pub first_request_id: u64,
    pub retry_delays_ms: [u64; MAX_BACKOFF_STEPS],
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScConnectionRecoveryEventV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub event_type: u32,
    pub value: u32,
    pub generation: u64,
    pub endpoint_id: u64,
    pub attempt_id: u64,
    pub timer_token: u64,
    pub session_generation: u64,
    pub reserved: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScConnectionRecoveryEffectV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub effect_type: u32,
    pub value: u32,
    pub generation: u64,
    pub endpoint_id: u64,
    pub attempt_id: u64,
    pub timer_token: u64,
    pub session_generation: u64,
    pub delay_ms: u64,
    pub reserved: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScConnectionRecoverySnapshotV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub phase: u32,
    pub path_state: u32,
    pub path_generation: u64,
    pub discovery_generation: u64,
    pub endpoint_id: u64,
    pub attempt_id: u64,
    pub retry_timer_token: u64,
    pub recovery_timer_token: u64,
    pub session_generation: u64,
    pub backoff_step: u32,
    pub reserved: u32,
}
