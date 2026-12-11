pub const SC_SOURCE_LIFECYCLE_MAX_EFFECTS: u32 = 1;

pub const SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED: u32 = 1;
pub const SC_SOURCE_LIFECYCLE_EVENT_STOP_REQUESTED: u32 = 2;
pub const SC_SOURCE_LIFECYCLE_EVENT_STOP_DRAINED: u32 = 3;

pub const SC_SOURCE_LIFECYCLE_EFFECT_START_DRIVERS: u32 = 1;
pub const SC_SOURCE_LIFECYCLE_EFFECT_STOP_DRIVERS: u32 = 2;
pub const SC_SOURCE_LIFECYCLE_EFFECT_STOPPED: u32 = 3;
pub const SC_SOURCE_LIFECYCLE_EFFECT_REJECTED: u32 = 4;

pub const SC_SOURCE_LIFECYCLE_REJECTION_NONE: u32 = 0;
pub const SC_SOURCE_LIFECYCLE_REJECTION_ALREADY_RUNNING: u32 = 1;
pub const SC_SOURCE_LIFECYCLE_REJECTION_GENERATION_EXHAUSTED: u32 = 2;

pub const SC_SOURCE_LIFECYCLE_PHASE_IDLE: u32 = 1;
pub const SC_SOURCE_LIFECYCLE_PHASE_RUNNING: u32 = 2;
pub const SC_SOURCE_LIFECYCLE_PHASE_STOPPING: u32 = 3;
pub const SC_SOURCE_LIFECYCLE_PHASE_STOPPED: u32 = 4;

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScSourceLifecycleConfigV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub first_generation: u64,
    pub reserved: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScSourceLifecycleEventV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub event_type: u32,
    pub reserved0: u32,
    pub generation: u64,
    pub reserved: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScSourceLifecycleEffectV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub effect_type: u32,
    pub rejection: u32,
    pub generation: u64,
    pub reserved: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScSourceLifecycleSnapshotV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub phase: u32,
    pub reserved0: u32,
    pub active_generation: u64,
    pub last_generation: u64,
    pub reserved: u64,
}
