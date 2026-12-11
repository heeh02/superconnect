use crate::media_recovery::{
    ScMediaRecovery as CoreMediaRecovery, MAX_ANCHOR_ATTEMPTS, MAX_MEDIA_RECOVERY_EFFECTS,
};

pub const SC_MEDIA_RECOVERY_MAX_ATTEMPTS: u32 = MAX_ANCHOR_ATTEMPTS as u32;
pub const SC_MEDIA_RECOVERY_MAX_EFFECTS: u32 = MAX_MEDIA_RECOVERY_EFFECTS as u32;

pub const SC_MEDIA_RECOVERY_BARRIER_RECEIVER_ACCEPTANCE: u32 = 1;
pub const SC_MEDIA_RECOVERY_BARRIER_RECEIVER_OUTPUT: u32 = 2;

pub const SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED: u32 = 1;
pub const SC_MEDIA_RECOVERY_EVENT_ANCHOR_PREPARED: u32 = 2;
pub const SC_MEDIA_RECOVERY_EVENT_LOCAL_SUBMITTED: u32 = 3;
pub const SC_MEDIA_RECOVERY_EVENT_RECEIVER_ACCEPTED: u32 = 4;
pub const SC_MEDIA_RECOVERY_EVENT_RECEIVER_OUTPUT: u32 = 5;
pub const SC_MEDIA_RECOVERY_EVENT_TIMEOUT: u32 = 6;
pub const SC_MEDIA_RECOVERY_EVENT_STREAM_GENERATION_CHANGED: u32 = 7;
pub const SC_MEDIA_RECOVERY_EVENT_ROUTE_UNAVAILABLE: u32 = 8;

pub const SC_MEDIA_RECOVERY_EFFECT_PAUSE_AUXILIARY: u32 = 1;
pub const SC_MEDIA_RECOVERY_EFFECT_REQUEST_RELIABLE_ANCHOR: u32 = 2;
pub const SC_MEDIA_RECOVERY_EFFECT_SUBMIT_RELIABLE_ANCHOR: u32 = 3;
pub const SC_MEDIA_RECOVERY_EFFECT_ARM_TIMEOUT: u32 = 4;
pub const SC_MEDIA_RECOVERY_EFFECT_CANCEL_TIMEOUT: u32 = 5;
pub const SC_MEDIA_RECOVERY_EFFECT_RESUME_AUXILIARY: u32 = 6;
pub const SC_MEDIA_RECOVERY_EFFECT_FALLBACK_RELIABLE: u32 = 7;
pub const SC_MEDIA_RECOVERY_EFFECT_NOTIFY_RECOVERED: u32 = 8;

pub const SC_MEDIA_RECOVERY_STATE_ACTIVE: u32 = 1;
pub const SC_MEDIA_RECOVERY_STATE_ANCHOR_REQUESTED: u32 = 2;
pub const SC_MEDIA_RECOVERY_STATE_AWAITING_LOCAL_SUBMISSION: u32 = 3;
pub const SC_MEDIA_RECOVERY_STATE_AWAITING_RECEIVER_ACCEPTANCE: u32 = 4;
pub const SC_MEDIA_RECOVERY_STATE_AWAITING_ANCHOR_OUTPUT: u32 = 5;
pub const SC_MEDIA_RECOVERY_STATE_FALLBACK_RELIABLE: u32 = 6;

pub const SC_MEDIA_RECOVERY_FALLBACK_ATTEMPTS_EXHAUSTED: u32 = 1;
pub const SC_MEDIA_RECOVERY_FALLBACK_IDENTIFIER_EXHAUSTED: u32 = 2;
pub const SC_MEDIA_RECOVERY_FALLBACK_ROUTE_UNAVAILABLE: u32 = 3;

pub const SC_MEDIA_RECOVERY_WIRE_ANCHOR: u32 = 1;
pub const SC_MEDIA_RECOVERY_WIRE_ACCEPTED: u32 = 2;
pub const SC_MEDIA_RECOVERY_WIRE_OUTPUT: u32 = 3;

pub const SC_VIDEO_CODEC_H264_V1: u32 = 1;
pub const SC_VIDEO_HDR_OFF_V1: u32 = 1;

pub const SC_KEYFRAME_REQUEST_REASON_UNSPECIFIED: u32 = 0;
pub const SC_KEYFRAME_REQUEST_REASON_UDP_GAP: u32 = 1;
pub const SC_KEYFRAME_REQUEST_REASON_UDP_REASSEMBLY_OVERFLOW: u32 = 2;
pub const SC_KEYFRAME_REQUEST_REASON_UDP_AUTH: u32 = 3;
pub const SC_KEYFRAME_REQUEST_REASON_DECODER_BACKLOG: u32 = 4;
pub const SC_KEYFRAME_REQUEST_REASON_DECODER_INPUT_FAILURE: u32 = 5;
pub const SC_KEYFRAME_REQUEST_REASON_DECODER_NOT_READY: u32 = 6;
pub const SC_KEYFRAME_REQUEST_REASON_DECODER_ERROR: u32 = 7;
pub const SC_KEYFRAME_REQUEST_REASON_CONFIG_REARM: u32 = 8;

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScMediaRecoveryConfigV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub barrier: u32,
    pub max_attempts: u32,
    pub stream_generation: u64,
    pub first_recovery_id: u64,
    pub first_timer_id: u64,
    pub reserved: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScMediaRecoveryEventV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub event_type: u32,
    pub reserved_u32: u32,
    pub generation: u64,
    pub recovery_id: u64,
    pub timer_id: u64,
    pub source_frame_id: u64,
    pub reserved: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScMediaRecoveryEffectV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub effect_type: u32,
    pub value: u32,
    pub generation: u64,
    pub recovery_id: u64,
    pub timer_id: u64,
    pub source_frame_id: u64,
    pub reserved: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScMediaRecoverySnapshotV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub state: u32,
    pub auxiliary_active: u32,
    pub generation: u64,
    pub recovery_id: u64,
    pub timer_id: u64,
    pub source_frame_id: u64,
    pub attempt: u32,
    pub reserved: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScMediaRecoveryWireV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub message_type: u32,
    pub reserved: u32,
    pub generation: u64,
    pub recovery_id: u64,
    pub source_frame_id: u64,
    pub reserved_u64: [u64; 2],
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScKeyframeRequestWireV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub reason: u32,
    pub reserved: u32,
    pub reserved_u64: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScVideoConfigWireV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub codec: u32,
    pub hdr: u32,
    pub width: u32,
    pub height: u32,
    pub refresh_rate: u32,
    pub low_latency: u8,
    pub reserved_u8: [u8; 3],
    pub reserved_u64: [u64; 2],
}

#[repr(C)]
pub struct ScMediaRecoveryV1 {
    pub(super) inner: CoreMediaRecovery,
}
