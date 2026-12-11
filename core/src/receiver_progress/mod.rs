//! Bounded receiver-side media progress facts.
//!
//! This reducer has no clock, socket, codec, surface, timer, or UI capability. A host records
//! facts only after work completed at the receiver. In particular, sender-side admission or
//! local-send completion is not a receiver acknowledgement.

mod reducer;
mod snapshot;
mod state;
mod transitions;
mod types;
pub(crate) mod wire;

pub use reducer::ScReceiverProgress;
pub use types::{
    ReceiverBottleneck, ReceiverBottleneckStage, ReceiverFatalReason, ReceiverProgressConfig,
    ReceiverProgressConfigError, ReceiverProgressEffect, ReceiverProgressEvent,
    ReceiverProgressIgnoreReason, ReceiverProgressPhase, ReceiverProgressSnapshot, ReceiverStage,
    MAX_TRACKED_RECEIVER_FRAMES, RECEIVER_IGNORE_REASON_COUNT, RECEIVER_STAGE_COUNT,
    RECEIVER_TRANSITION_COUNT,
};
pub use wire::{
    decode_receiver_progress_wire_v1, encode_receiver_progress_wire_v1,
    ReceiverProgressWireErrorV1, ReceiverProgressWireV1, RECEIVER_PROGRESS_WIRE_MAX_BYTES_V1,
    RECEIVER_PROGRESS_WIRE_SCHEMA_VERSION_V1, RECEIVER_PROGRESS_WIRE_STAGE_COUNT_V1,
    RECEIVER_PROGRESS_WIRE_TYPE_V1,
};

pub use crate::media_ledger::SourceFrameId;
pub use crate::session_generation::SessionGeneration;
