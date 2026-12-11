use std::mem::size_of;
use std::ptr;

use crate::receiver_presentation::ScReceiverPresentation;

use super::super::{
    byte_ranges_are_disjoint, checked_byte_range, ffi_guard, pointer_is_aligned,
    versioned_pointer_status, ScStatus, SC_INTERNAL_ERROR, SC_INVALID_ARGUMENT, SC_OK,
};
use super::mapping::{config_from_ffi, event_from_ffi, snapshot_to_ffi, update_to_ffi};
use super::schema::*;

#[repr(C)]
pub struct ScReceiverPresentationV1 {
    inner: ScReceiverPresentation,
}

fn handle_range(handle: *const ScReceiverPresentationV1) -> Option<(usize, usize)> {
    checked_byte_range(handle.cast::<u8>(), size_of::<ScReceiverPresentationV1>())
}

#[no_mangle]
pub unsafe extern "C" fn sc_receiver_presentation_new_v1(
    config: *const ScReceiverPresentationConfigV1,
    output: *mut *mut ScReceiverPresentationV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        let status = versioned_pointer_status(config);
        if status != SC_OK {
            return status;
        }
        if output.is_null() || !pointer_is_aligned(output) {
            return SC_INVALID_ARGUMENT;
        }
        let Some(config_range) = checked_byte_range(
            config.cast::<u8>(),
            size_of::<ScReceiverPresentationConfigV1>(),
        ) else {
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
        let Some(config) = config_from_ffi(config.read()) else {
            return SC_INVALID_ARGUMENT;
        };
        let Ok(inner) = ScReceiverPresentation::new(config) else {
            return SC_INVALID_ARGUMENT;
        };
        output.write(Box::into_raw(Box::new(ScReceiverPresentationV1 { inner })));
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_receiver_presentation_free_v1(
    presentation: *mut ScReceiverPresentationV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if presentation.is_null() {
            return SC_OK;
        }
        if !pointer_is_aligned(presentation) {
            return SC_INVALID_ARGUMENT;
        }
        drop(Box::from_raw(presentation));
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_receiver_presentation_apply_v1(
    presentation: *mut ScReceiverPresentationV1,
    event: *const ScReceiverPresentationEventV1,
    output: *mut ScReceiverPresentationUpdateV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if presentation.is_null() || !pointer_is_aligned(presentation) {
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
        let Some(handle_range) = handle_range(presentation) else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(event_range) = checked_byte_range(
            event.cast::<u8>(),
            size_of::<ScReceiverPresentationEventV1>(),
        ) else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(output_range) = checked_byte_range(
            output.cast::<u8>(),
            size_of::<ScReceiverPresentationUpdateV1>(),
        ) else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[handle_range, event_range, output_range]) {
            return SC_INVALID_ARGUMENT;
        }
        let Some(event) = event_from_ffi(event.read()) else {
            return SC_INVALID_ARGUMENT;
        };
        let struct_size = output.cast::<u32>().read_unaligned();
        let update = (&mut *presentation).inner.apply(event);
        output.write(update_to_ffi(update, struct_size));
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_receiver_presentation_snapshot_v1(
    presentation: *const ScReceiverPresentationV1,
    output: *mut ScReceiverPresentationSnapshotV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if presentation.is_null() || !pointer_is_aligned(presentation) {
            return SC_INVALID_ARGUMENT;
        }
        let status = versioned_pointer_status(output);
        if status != SC_OK {
            return status;
        }
        let Some(handle_range) = handle_range(presentation) else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(output_range) = checked_byte_range(
            output.cast::<u8>(),
            size_of::<ScReceiverPresentationSnapshotV1>(),
        ) else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[handle_range, output_range]) {
            return SC_INVALID_ARGUMENT;
        }
        let struct_size = output.cast::<u32>().read_unaligned();
        output.write(snapshot_to_ffi(
            (&*presentation).inner.snapshot(),
            struct_size,
        ));
        SC_OK
    })
}
