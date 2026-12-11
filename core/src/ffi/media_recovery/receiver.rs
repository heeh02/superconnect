use std::{mem::size_of, num::NonZeroU64, ptr};

use super::super::{
    byte_ranges_are_disjoint, checked_byte_range, ffi_guard, pointer_is_aligned,
    versioned_pointer_status, ScStatus, SC_API_VERSION_V1, SC_INTERNAL_ERROR, SC_INVALID_ARGUMENT,
    SC_OK,
};
use crate::media_recovery::{
    MediaReceiverEvent, MediaReceiverIgnore, MediaReceiverResult, ReceiverAnchorBinding,
    ReceiverAnchorIdentity, ScMediaReceiver,
};

mod schema;
pub use schema::*;

pub struct ScMediaReceiverV1 {
    inner: ScMediaReceiver,
}

fn range<T>(value: *const T) -> Option<(usize, usize)> {
    checked_byte_range(value.cast(), size_of::<T>())
}

fn event(value: ScMediaReceiverEventV1) -> Option<MediaReceiverEvent> {
    if value.reserved != 0 {
        return None;
    }
    let decoder_generation = NonZeroU64::new(value.decoder_generation)?;
    if value.event_type == SC_MEDIA_RECEIVER_EVENT_DECODER_RESET {
        return (value.keyframe == 0
            && value.stream_epoch == 0
            && value.recovery_id == 0
            && value.source_frame_id == 0)
            .then_some(MediaReceiverEvent::DecoderReset(decoder_generation));
    }
    let stream_epoch = NonZeroU64::new(value.stream_epoch)?;
    let source_frame_id = NonZeroU64::new(value.source_frame_id)?;
    if value.event_type == SC_MEDIA_RECEIVER_EVENT_FRAME {
        return (value.keyframe <= 1 && value.recovery_id == 0).then_some(
            MediaReceiverEvent::Frame {
                decoder_generation,
                stream_epoch,
                source_frame_id,
                keyframe: value.keyframe == 1,
            },
        );
    }
    if value.keyframe != 0 {
        return None;
    }
    let binding = ReceiverAnchorBinding {
        decoder_generation,
        identity: ReceiverAnchorIdentity {
            stream_epoch,
            source_frame_id,
            recovery_id: NonZeroU64::new(value.recovery_id)?,
        },
    };
    match value.event_type {
        SC_MEDIA_RECEIVER_EVENT_MARKER => Some(MediaReceiverEvent::Marker(binding)),
        SC_MEDIA_RECEIVER_EVENT_ACCEPTED => Some(MediaReceiverEvent::Accepted(binding)),
        SC_MEDIA_RECEIVER_EVENT_OUTPUT => Some(MediaReceiverEvent::Output(binding)),
        _ => None,
    }
}

fn result(value: MediaReceiverResult, struct_size: u32) -> ScMediaReceiverResultV1 {
    let (kind, reason, binding) = match value {
        MediaReceiverResult::Ignored(reason) => (
            SC_MEDIA_RECEIVER_RESULT_IGNORED,
            match reason {
                MediaReceiverIgnore::NoCorrelation => SC_MEDIA_RECEIVER_REASON_NO_CORRELATION,
                MediaReceiverIgnore::StaleDecoder => SC_MEDIA_RECEIVER_REASON_STALE_DECODER,
                MediaReceiverIgnore::DuplicateOrOlder => {
                    SC_MEDIA_RECEIVER_REASON_DUPLICATE_OR_OLDER
                }
                MediaReceiverIgnore::FrameMismatch => SC_MEDIA_RECEIVER_REASON_FRAME_MISMATCH,
                MediaReceiverIgnore::OutOfOrder => SC_MEDIA_RECEIVER_REASON_OUT_OF_ORDER,
            },
            None,
        ),
        MediaReceiverResult::RejectedEpoch => (
            SC_MEDIA_RECEIVER_RESULT_REJECTED,
            SC_MEDIA_RECEIVER_REASON_EPOCH_MISMATCH,
            None,
        ),
        MediaReceiverResult::Pending(b) => (SC_MEDIA_RECEIVER_RESULT_PENDING, 0, Some(b)),
        MediaReceiverResult::Armed(b) => (SC_MEDIA_RECEIVER_RESULT_ARMED, 0, Some(b)),
        MediaReceiverResult::Bound(b) => (SC_MEDIA_RECEIVER_RESULT_BOUND, 0, Some(b)),
        MediaReceiverResult::AcceptedAck(b) => (SC_MEDIA_RECEIVER_RESULT_ACCEPTED_ACK, 0, Some(b)),
        MediaReceiverResult::OutputAck(b) => (SC_MEDIA_RECEIVER_RESULT_OUTPUT_ACK, 0, Some(b)),
        MediaReceiverResult::Reset => (SC_MEDIA_RECEIVER_RESULT_RESET, 0, None),
    };
    ScMediaReceiverResultV1 {
        struct_size,
        api_version: SC_API_VERSION_V1,
        kind,
        reason,
        decoder_generation: binding.map_or(0, |b| b.decoder_generation.get()),
        stream_epoch: binding.map_or(0, |b| b.identity.stream_epoch.get()),
        recovery_id: binding.map_or(0, |b| b.identity.recovery_id.get()),
        source_frame_id: binding.map_or(0, |b| b.identity.source_frame_id.get()),
        reserved: 0,
    }
}

/// # Safety
/// Config and output must be valid aligned disjoint allocations of their declared sizes.
#[no_mangle]
pub unsafe extern "C" fn sc_media_receiver_new_v1(
    config: *const ScMediaReceiverConfigV1,
    output: *mut *mut ScMediaReceiverV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        let status = versioned_pointer_status(config);
        if status != SC_OK {
            return status;
        }
        if output.is_null() || !pointer_is_aligned(output) {
            return SC_INVALID_ARGUMENT;
        }
        let (Some(config_range), Some(output_range)) = (range(config), range(output)) else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[config_range, output_range]) {
            return SC_INVALID_ARGUMENT;
        }
        let value = config.read();
        let Some(generation) = NonZeroU64::new(value.decoder_generation) else {
            return SC_INVALID_ARGUMENT;
        };
        if value.reserved != 0 {
            return SC_INVALID_ARGUMENT;
        }
        output.write(Box::into_raw(Box::new(ScMediaReceiverV1 {
            inner: ScMediaReceiver::new(generation),
        })));
        SC_OK
    })
}

/// # Safety
/// A non-null handle must be live and uniquely owned; this consumes it exactly once.
#[no_mangle]
pub unsafe extern "C" fn sc_media_receiver_free_v1(receiver: *mut ScMediaReceiverV1) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if receiver.is_null() {
            return SC_OK;
        }
        if !pointer_is_aligned(receiver) {
            return SC_INVALID_ARGUMENT;
        }
        drop(Box::from_raw(receiver));
        SC_OK
    })
}

/// # Safety
/// Live serially-owned handle and valid initialized records must be disjoint and aligned.
#[no_mangle]
pub unsafe extern "C" fn sc_media_receiver_apply_v1(
    receiver: *mut ScMediaReceiverV1,
    input: *const ScMediaReceiverEventV1,
    output: *mut ScMediaReceiverResultV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if receiver.is_null() || !pointer_is_aligned(receiver) {
            return SC_INVALID_ARGUMENT;
        }
        for status in [
            versioned_pointer_status(input),
            versioned_pointer_status(output),
        ] {
            if status != SC_OK {
                return status;
            }
        }
        let (Some(h), Some(i), Some(o)) = (range(receiver), range(input), range(output)) else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[h, i, o]) {
            return SC_INVALID_ARGUMENT;
        }
        let Some(event) = event(input.read()) else {
            return SC_INVALID_ARGUMENT;
        };
        let output_size = ptr::addr_of!((*output).struct_size).read();
        let value = (*receiver).inner.apply(event);
        output.write(result(value, output_size));
        SC_OK
    })
}
