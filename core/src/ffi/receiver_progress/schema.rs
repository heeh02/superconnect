use crate::receiver_progress::{
    MAX_TRACKED_RECEIVER_FRAMES, RECEIVER_IGNORE_REASON_COUNT, RECEIVER_STAGE_COUNT,
    RECEIVER_TRANSITION_COUNT,
};

pub const SC_RECEIVER_PROGRESS_MAX_TRACKED_FRAMES: u32 = MAX_TRACKED_RECEIVER_FRAMES as u32;
pub const SC_RECEIVER_PROGRESS_STAGE_COUNT: u32 = RECEIVER_STAGE_COUNT as u32;
pub const SC_RECEIVER_PROGRESS_TRANSITION_COUNT: u32 = RECEIVER_TRANSITION_COUNT as u32;
pub const SC_RECEIVER_PROGRESS_IGNORE_REASON_COUNT: u32 = RECEIVER_IGNORE_REASON_COUNT as u32;

pub const SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE: u32 = 1;
pub const SC_RECEIVER_PROGRESS_EVENT_DECODER_SUBMIT: u32 = 2;
pub const SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT: u32 = 3;
pub const SC_RECEIVER_PROGRESS_EVENT_RENDER_CALLED: u32 = 4;
pub const SC_RECEIVER_PROGRESS_EVENT_PRESENTED: u32 = 5;
pub const SC_RECEIVER_PROGRESS_EVENT_AWAITING_ANCHOR: u32 = 6;
pub const SC_RECEIVER_PROGRESS_EVENT_RECOVERY_STARTED: u32 = 7;
pub const SC_RECEIVER_PROGRESS_EVENT_FATAL: u32 = 8;
pub const SC_RECEIVER_PROGRESS_EVENT_RESET: u32 = 9;
pub const SC_RECEIVER_PROGRESS_EVENT_OBSERVATION_ENDED: u32 = 10;

pub const SC_RECEIVER_PROGRESS_STAGE_RECEIVER_COMPLETE: u32 = 1;
pub const SC_RECEIVER_PROGRESS_STAGE_DECODER_SUBMIT: u32 = 2;
pub const SC_RECEIVER_PROGRESS_STAGE_DECODER_OUTPUT: u32 = 3;
pub const SC_RECEIVER_PROGRESS_STAGE_RENDER_CALLED: u32 = 4;
pub const SC_RECEIVER_PROGRESS_STAGE_PRESENTED: u32 = 5;

pub const SC_RECEIVER_PROGRESS_PHASE_AWAITING_ANCHOR: u32 = 1;
pub const SC_RECEIVER_PROGRESS_PHASE_ACTIVE: u32 = 2;
pub const SC_RECEIVER_PROGRESS_PHASE_RECOVERING: u32 = 3;
pub const SC_RECEIVER_PROGRESS_PHASE_FATAL: u32 = 4;

pub const SC_RECEIVER_PROGRESS_FATAL_DECODER: u32 = 1;
pub const SC_RECEIVER_PROGRESS_FATAL_RENDERER: u32 = 2;
pub const SC_RECEIVER_PROGRESS_FATAL_SURFACE: u32 = 3;
pub const SC_RECEIVER_PROGRESS_FATAL_INTERNAL: u32 = 4;

pub const SC_RECEIVER_PROGRESS_EFFECT_STAGE_RECORDED: u32 = 1;
pub const SC_RECEIVER_PROGRESS_EFFECT_PHASE_CHANGED: u32 = 2;
pub const SC_RECEIVER_PROGRESS_EFFECT_FATAL_LATCHED: u32 = 3;
pub const SC_RECEIVER_PROGRESS_EFFECT_IGNORED: u32 = 4;
pub const SC_RECEIVER_PROGRESS_EFFECT_OBSERVATION_ENDED: u32 = 5;

pub const SC_RECEIVER_PROGRESS_EFFECT_FLAG_TRACKED: u32 = 1 << 0;
pub const SC_RECEIVER_PROGRESS_EFFECT_FLAG_ANCHOR_ACTIVATED: u32 = 1 << 1;

pub const SC_RECEIVER_PROGRESS_IGNORE_STALE_GENERATION: u32 = 1;
pub const SC_RECEIVER_PROGRESS_IGNORE_DUPLICATE: u32 = 2;
pub const SC_RECEIVER_PROGRESS_IGNORE_OUT_OF_ORDER: u32 = 3;
pub const SC_RECEIVER_PROGRESS_IGNORE_CAPACITY: u32 = 4;
pub const SC_RECEIVER_PROGRESS_IGNORE_INVALID_FACT: u32 = 5;
pub const SC_RECEIVER_PROGRESS_IGNORE_TIMESTAMP_REGRESSION: u32 = 6;
pub const SC_RECEIVER_PROGRESS_IGNORE_STALE_FRAME: u32 = 7;
pub const SC_RECEIVER_PROGRESS_IGNORE_AWAITING_ANCHOR: u32 = 8;
pub const SC_RECEIVER_PROGRESS_IGNORE_FATAL: u32 = 9;

pub const SC_RECEIVER_PROGRESS_BOTTLENECK_NONE: u32 = 0;
pub const SC_RECEIVER_PROGRESS_BOTTLENECK_AWAITING_ANCHOR: u32 = 1;
pub const SC_RECEIVER_PROGRESS_BOTTLENECK_DECODER_SUBMIT: u32 = 2;
pub const SC_RECEIVER_PROGRESS_BOTTLENECK_DECODER_OUTPUT: u32 = 3;
pub const SC_RECEIVER_PROGRESS_BOTTLENECK_RENDER_CALLED: u32 = 4;
pub const SC_RECEIVER_PROGRESS_BOTTLENECK_PRESENTED: u32 = 5;
pub const SC_RECEIVER_PROGRESS_BOTTLENECK_FATAL: u32 = 6;

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScReceiverProgressConfigV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub max_tracked_frames: u32,
    pub reserved: u32,
    pub session_generation: u64,
    pub started_at_us: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScReceiverProgressEventV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub event_type: u32,
    pub anchor: u32,
    pub fatal_reason: u32,
    pub reserved: u32,
    pub session_generation: u64,
    pub source_frame_id: u64,
    pub observed_at_us: u64,
    pub reserved_u64: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScReceiverProgressEffectV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub effect_type: u32,
    pub stage: u32,
    pub phase: u32,
    pub previous_phase: u32,
    pub ignore_reason: u32,
    pub fatal_reason: u32,
    pub flags: u32,
    pub reserved: u32,
    pub session_generation: u64,
    pub source_frame_id: u64,
    pub flushed_frames: u64,
    pub reserved_u64: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScReceiverProgressSnapshotV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub phase: u32,
    pub fatal_reason: u32,
    pub bottleneck_stage: u32,
    pub tracked_frames: u32,
    pub in_flight_frames: u32,
    pub reserved: u32,
    pub session_generation: u64,
    pub phase_since_us: u64,
    pub phase_age_us: u64,
    pub latest_event_at_us: u64,
    pub stage_counts: [u64; RECEIVER_STAGE_COUNT],
    pub latest_source_frame_ids: [u64; RECEIVER_STAGE_COUNT],
    pub latest_observed_at_us: [u64; RECEIVER_STAGE_COUNT],
    pub last_stage_latency_us: [u64; RECEIVER_TRANSITION_COUNT],
    pub max_stage_latency_us: [u64; RECEIVER_TRANSITION_COUNT],
    pub ignored_counts: [u64; RECEIVER_IGNORE_REASON_COUNT],
    pub bottleneck_source_frame_id: u64,
    pub bottleneck_since_us: u64,
    pub bottleneck_age_us: u64,
    pub reset_count: u64,
    pub recovery_count: u64,
    pub fatal_count: u64,
    pub reserved_u64: [u64; 2],
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScReceiverProgressWireV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub session_generation: u32,
    pub awaiting_keyframe: u32,
    pub decoder_generation: u64,
    pub stage_counts: [u64; RECEIVER_TRANSITION_COUNT],
    pub latest_source_frame_ids: [u32; RECEIVER_TRANSITION_COUNT],
}
