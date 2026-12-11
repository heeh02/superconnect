use std::mem::size_of;
use std::ptr;

use crate::receiver_progress::{ReceiverProgressConfig, ScReceiverProgress, SessionGeneration};

use super::super::{
    byte_ranges_are_disjoint, checked_byte_range, ffi_guard, pointer_is_aligned,
    versioned_pointer_status, ScStatus, SC_INTERNAL_ERROR, SC_INVALID_ARGUMENT, SC_OK,
};
use super::mapping::{effect_to_ffi, event_from_ffi, snapshot_to_ffi};
use super::schema::*;

/// Opaque, single-owner receiver progress handle.
#[repr(C)]
pub struct ScReceiverProgressV1 {
    inner: ScReceiverProgress,
}

fn handle_range(handle: *const ScReceiverProgressV1) -> Option<(usize, usize)> {
    checked_byte_range(handle.cast::<u8>(), size_of::<ScReceiverProgressV1>())
}

#[no_mangle]
pub unsafe extern "C" fn sc_receiver_progress_new_v1(
    config: *const ScReceiverProgressConfigV1,
    output: *mut *mut ScReceiverProgressV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        let status = versioned_pointer_status(config);
        if status != SC_OK {
            return status;
        }
        if output.is_null() || !pointer_is_aligned(output) {
            return SC_INVALID_ARGUMENT;
        }
        let Some(config_range) =
            checked_byte_range(config.cast::<u8>(), size_of::<ScReceiverProgressConfigV1>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(output_range) = checked_byte_range(output.cast::<u8>(), size_of::<*mut u8>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[config_range, output_range]) {
            return SC_INVALID_ARGUMENT;
        }
        output.write(ptr::null_mut());
        let config = config.read();
        if config.reserved != 0 || config.session_generation == 0 || config.started_at_us == 0 {
            return SC_INVALID_ARGUMENT;
        }
        let Ok(safe_config) = ReceiverProgressConfig::new(config.max_tracked_frames as usize)
        else {
            return SC_INVALID_ARGUMENT;
        };
        let Ok(inner) = ScReceiverProgress::new(
            safe_config,
            SessionGeneration::new(config.session_generation),
            config.started_at_us,
        ) else {
            return SC_INVALID_ARGUMENT;
        };
        output.write(Box::into_raw(Box::new(ScReceiverProgressV1 { inner })));
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_receiver_progress_free_v1(
    progress: *mut ScReceiverProgressV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if progress.is_null() {
            return SC_OK;
        }
        if !pointer_is_aligned(progress) {
            return SC_INVALID_ARGUMENT;
        }
        drop(Box::from_raw(progress));
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_receiver_progress_apply_v1(
    progress: *mut ScReceiverProgressV1,
    event: *const ScReceiverProgressEventV1,
    output: *mut ScReceiverProgressEffectV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if progress.is_null() || !pointer_is_aligned(progress) {
            return SC_INVALID_ARGUMENT;
        }
        let event_status = versioned_pointer_status(event);
        if event_status != SC_OK {
            return event_status;
        }
        let output_status = versioned_pointer_status(output);
        if output_status != SC_OK {
            return output_status;
        }
        let Some(handle_range) = handle_range(progress) else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(event_range) =
            checked_byte_range(event.cast::<u8>(), size_of::<ScReceiverProgressEventV1>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(output_range) =
            checked_byte_range(output.cast::<u8>(), size_of::<ScReceiverProgressEffectV1>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[handle_range, event_range, output_range]) {
            return SC_INVALID_ARGUMENT;
        }
        let Some(event) = event_from_ffi(event.read()) else {
            return SC_INVALID_ARGUMENT;
        };
        let struct_size = output.cast::<u32>().read_unaligned();
        let effect = (&mut *progress).inner.apply(event);
        let generation = (&*progress).inner.snapshot(0).session_generation;
        output.write(effect_to_ffi(effect, generation, struct_size));
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_receiver_progress_snapshot_v1(
    progress: *const ScReceiverProgressV1,
    observed_at_us: u64,
    output: *mut ScReceiverProgressSnapshotV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if progress.is_null() || !pointer_is_aligned(progress) || observed_at_us == 0 {
            return SC_INVALID_ARGUMENT;
        }
        let status = versioned_pointer_status(output);
        if status != SC_OK {
            return status;
        }
        let Some(handle_range) = handle_range(progress) else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(output_range) = checked_byte_range(
            output.cast::<u8>(),
            size_of::<ScReceiverProgressSnapshotV1>(),
        ) else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[handle_range, output_range]) {
            return SC_INVALID_ARGUMENT;
        }
        let struct_size = output.cast::<u32>().read_unaligned();
        let snapshot = (&*progress).inner.snapshot(observed_at_us);
        output.write(snapshot_to_ffi(snapshot, struct_size));
        SC_OK
    })
}
