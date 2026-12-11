pub const SC_MEDIA_RECEIVER_EVENT_MARKER: u32 = 1;
pub const SC_MEDIA_RECEIVER_EVENT_FRAME: u32 = 2;
pub const SC_MEDIA_RECEIVER_EVENT_ACCEPTED: u32 = 3;
pub const SC_MEDIA_RECEIVER_EVENT_OUTPUT: u32 = 4;
pub const SC_MEDIA_RECEIVER_EVENT_DECODER_RESET: u32 = 5;

pub const SC_MEDIA_RECEIVER_RESULT_IGNORED: u32 = 1;
pub const SC_MEDIA_RECEIVER_RESULT_REJECTED: u32 = 2;
pub const SC_MEDIA_RECEIVER_RESULT_PENDING: u32 = 3;
pub const SC_MEDIA_RECEIVER_RESULT_ARMED: u32 = 4;
pub const SC_MEDIA_RECEIVER_RESULT_BOUND: u32 = 5;
pub const SC_MEDIA_RECEIVER_RESULT_ACCEPTED_ACK: u32 = 6;
pub const SC_MEDIA_RECEIVER_RESULT_OUTPUT_ACK: u32 = 7;
pub const SC_MEDIA_RECEIVER_RESULT_RESET: u32 = 8;

pub const SC_MEDIA_RECEIVER_REASON_NONE: u32 = 0;
pub const SC_MEDIA_RECEIVER_REASON_NO_CORRELATION: u32 = 1;
pub const SC_MEDIA_RECEIVER_REASON_STALE_DECODER: u32 = 2;
pub const SC_MEDIA_RECEIVER_REASON_DUPLICATE_OR_OLDER: u32 = 3;
pub const SC_MEDIA_RECEIVER_REASON_FRAME_MISMATCH: u32 = 4;
pub const SC_MEDIA_RECEIVER_REASON_OUT_OF_ORDER: u32 = 5;
pub const SC_MEDIA_RECEIVER_REASON_EPOCH_MISMATCH: u32 = 6;

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScMediaReceiverConfigV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub decoder_generation: u64,
    pub reserved: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScMediaReceiverEventV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub event_type: u32,
    pub keyframe: u32,
    pub decoder_generation: u64,
    pub stream_epoch: u64,
    pub recovery_id: u64,
    pub source_frame_id: u64,
    pub reserved: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScMediaReceiverResultV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub kind: u32,
    pub reason: u32,
    pub decoder_generation: u64,
    pub stream_epoch: u64,
    pub recovery_id: u64,
    pub source_frame_id: u64,
    pub reserved: u64,
}
