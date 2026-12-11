use crate::listener_lifecycle::{MAX_LISTENER_BACKOFF_STEPS, MAX_LISTENER_EFFECTS_PER_EVENT};

pub const SC_LISTENER_MAX_BACKOFF_STEPS: u32 = MAX_LISTENER_BACKOFF_STEPS as u32;
pub const SC_LISTENER_MAX_EFFECTS: u32 = MAX_LISTENER_EFFECTS_PER_EVENT as u32;

pub const SC_LISTENER_EVENT_APP_STARTED: u32 = 1;
pub const SC_LISTENER_EVENT_APP_STOPPED: u32 = 2;
pub const SC_LISTENER_EVENT_WIRELESS_ENDPOINT_AVAILABLE: u32 = 3;
pub const SC_LISTENER_EVENT_WIRELESS_ENDPOINT_CHANGED: u32 = 4;
pub const SC_LISTENER_EVENT_WIRELESS_ENDPOINT_UNAVAILABLE: u32 = 5;
pub const SC_LISTENER_EVENT_BIND_SUCCEEDED: u32 = 6;
pub const SC_LISTENER_EVENT_BIND_FAILED: u32 = 7;
pub const SC_LISTENER_EVENT_TIMER_FIRED: u32 = 8;

pub const SC_LISTENER_EFFECT_START_LISTENER: u32 = 1;
pub const SC_LISTENER_EFFECT_STOP_LISTENER: u32 = 2;
pub const SC_LISTENER_EFFECT_ARM_TIMER: u32 = 3;
pub const SC_LISTENER_EFFECT_CANCEL_TIMER: u32 = 4;
pub const SC_LISTENER_EFFECT_STATUS: u32 = 5;

pub const SC_LISTENER_ROUTE_NONE: u32 = 0;
pub const SC_LISTENER_ROUTE_WIRED: u32 = 1;
pub const SC_LISTENER_ROUTE_WIRELESS: u32 = 2;

pub const SC_LISTENER_STATUS_APP_STARTED: u32 = 1;
pub const SC_LISTENER_STATUS_APP_STOPPED: u32 = 2;
pub const SC_LISTENER_STATUS_BINDING: u32 = 3;
pub const SC_LISTENER_STATUS_LISTENING: u32 = 4;
pub const SC_LISTENER_STATUS_RETRY_SCHEDULED: u32 = 5;
pub const SC_LISTENER_STATUS_ENDPOINT_UNAVAILABLE: u32 = 6;
pub const SC_LISTENER_STATUS_ROUTE_STOPPED: u32 = 7;
pub const SC_LISTENER_STATUS_IDENTIFIER_SPACE_EXHAUSTED: u32 = 8;

pub const SC_LISTENER_PHASE_STOPPED: u32 = 1;
pub const SC_LISTENER_PHASE_BINDING: u32 = 2;
pub const SC_LISTENER_PHASE_LISTENING: u32 = 3;
pub const SC_LISTENER_PHASE_WAITING_RETRY: u32 = 4;

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScListenerLifecycleConfigV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub wired_enabled: u32,
    pub retry_delay_count: u32,
    pub first_operation_id: u64,
    pub retry_delays_ms: [u64; MAX_LISTENER_BACKOFF_STEPS],
    pub reserved: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScListenerLifecycleEventV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub event_type: u32,
    pub route: u32,
    pub endpoint_generation: u64,
    pub attempt_id: u64,
    pub timer_token: u64,
    pub reserved: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScListenerLifecycleEffectV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub effect_type: u32,
    pub route: u32,
    pub status: u32,
    pub backoff_step: u32,
    pub endpoint_generation: u64,
    pub attempt_id: u64,
    pub timer_token: u64,
    pub delay_ms: u64,
    pub reserved: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScListenerLifecycleSnapshotV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub running: u32,
    pub wired_enabled: u32,
    pub wireless_observation_generation: u64,
    pub wireless_endpoint_generation: u64,
    pub wired_phase: u32,
    pub wireless_phase: u32,
    pub wired_attempt_id: u64,
    pub wireless_attempt_id: u64,
    pub wired_retry_token: u64,
    pub wireless_retry_token: u64,
    pub wired_backoff_step: u32,
    pub wireless_backoff_step: u32,
    pub next_operation_id: u64,
    pub reserved: u64,
}
