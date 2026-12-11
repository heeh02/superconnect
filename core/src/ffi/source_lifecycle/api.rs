use std::mem::size_of;
use std::ptr;

use crate::source_lifecycle::{
    ScSourceLifecycle, SourceGeneration, MAX_SOURCE_LIFECYCLE_EFFECTS_PER_EVENT,
};

use super::super::{
    byte_ranges_are_disjoint, checked_byte_range, ffi_guard, pointer_is_aligned,
    versioned_pointer_status, ScStatus, SC_API_VERSION_V1, SC_BUFFER_TOO_SMALL, SC_INTERNAL_ERROR,
    SC_INVALID_ARGUMENT, SC_OK,
};
use super::mapping::{effect_to_ffi, event_from_ffi, phase_value};
use super::schema::*;

#[repr(C)]
pub struct ScSourceLifecycleV1 {
    inner: ScSourceLifecycle,
}

fn handle_range(handle: *const ScSourceLifecycleV1) -> Option<(usize, usize)> {
    checked_byte_range(handle.cast::<u8>(), size_of::<ScSourceLifecycleV1>())
}

#[no_mangle]
pub unsafe extern "C" fn sc_source_lifecycle_new_v1(
    config: *const ScSourceLifecycleConfigV1,
    output: *mut *mut ScSourceLifecycleV1,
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
            checked_byte_range(config.cast::<u8>(), size_of::<ScSourceLifecycleConfigV1>())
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
        if config.first_generation == 0 || config.reserved != 0 {
            return SC_INVALID_ARGUMENT;
        }
        let Ok(inner) = ScSourceLifecycle::with_first_generation(config.first_generation) else {
            return SC_INVALID_ARGUMENT;
        };
        output.write(Box::into_raw(Box::new(ScSourceLifecycleV1 { inner })));
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_source_lifecycle_free_v1(
    lifecycle: *mut ScSourceLifecycleV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if lifecycle.is_null() {
            return SC_OK;
        }
        if !pointer_is_aligned(lifecycle) {
            return SC_INVALID_ARGUMENT;
        }
        drop(Box::from_raw(lifecycle));
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_source_lifecycle_apply_v1(
    lifecycle: *mut ScSourceLifecycleV1,
    event: *const ScSourceLifecycleEventV1,
    effects: *mut ScSourceLifecycleEffectV1,
    effect_capacity: u32,
    effect_count: *mut u32,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if lifecycle.is_null() || !pointer_is_aligned(lifecycle) {
            return SC_INVALID_ARGUMENT;
        }
        let status = versioned_pointer_status(event);
        if status != SC_OK {
            return status;
        }
        if effect_count.is_null() || !pointer_is_aligned(effect_count) {
            return SC_INVALID_ARGUMENT;
        }
        let Some(handle_range) = handle_range(lifecycle) else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(event_range) =
            checked_byte_range(event.cast::<u8>(), size_of::<ScSourceLifecycleEventV1>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(count_range) = checked_byte_range(effect_count.cast::<u8>(), size_of::<u32>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[handle_range, event_range, count_range]) {
            return SC_INVALID_ARGUMENT;
        }
        let Some(event) = event_from_ffi(event.read()) else {
            return SC_INVALID_ARGUMENT;
        };
        if effect_capacity < SC_SOURCE_LIFECYCLE_MAX_EFFECTS {
            effect_count.write(SC_SOURCE_LIFECYCLE_MAX_EFFECTS);
            return SC_BUFFER_TOO_SMALL;
        }
        if effects.is_null() || !pointer_is_aligned(effects) {
            return SC_INVALID_ARGUMENT;
        }
        let Some(effects_bytes) = size_of::<ScSourceLifecycleEffectV1>()
            .checked_mul(MAX_SOURCE_LIFECYCLE_EFFECTS_PER_EVENT)
        else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(effects_range) = checked_byte_range(effects.cast::<u8>(), effects_bytes) else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[handle_range, event_range, effects_range, count_range]) {
            return SC_INVALID_ARGUMENT;
        }

        match (&mut *lifecycle).inner.apply(event) {
            Some(effect) => {
                effects.write(effect_to_ffi(effect));
                effect_count.write(1);
            }
            None => effect_count.write(0),
        }
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_source_lifecycle_accepts_callback_v1(
    lifecycle: *const ScSourceLifecycleV1,
    generation: u64,
    accepted: *mut u32,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if lifecycle.is_null() || !pointer_is_aligned(lifecycle) {
            return SC_INVALID_ARGUMENT;
        }
        if accepted.is_null() || !pointer_is_aligned(accepted) {
            return SC_INVALID_ARGUMENT;
        }
        let Some(handle_range) = handle_range(lifecycle) else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(accepted_range) = checked_byte_range(accepted.cast::<u8>(), size_of::<u32>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[handle_range, accepted_range]) {
            return SC_INVALID_ARGUMENT;
        }
        accepted.write(u32::from(
            (&*lifecycle)
                .inner
                .accepts_callback(SourceGeneration::new(generation)),
        ));
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_source_lifecycle_snapshot_v1(
    lifecycle: *const ScSourceLifecycleV1,
    output: *mut ScSourceLifecycleSnapshotV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if lifecycle.is_null() || !pointer_is_aligned(lifecycle) {
            return SC_INVALID_ARGUMENT;
        }
        let status = versioned_pointer_status(output);
        if status != SC_OK {
            return status;
        }
        let Some(handle_range) = handle_range(lifecycle) else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(output_range) = checked_byte_range(
            output.cast::<u8>(),
            size_of::<ScSourceLifecycleSnapshotV1>(),
        ) else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[handle_range, output_range]) {
            return SC_INVALID_ARGUMENT;
        }
        let struct_size = output.cast::<u32>().read_unaligned();
        let snapshot = (&*lifecycle).inner.snapshot();
        output.write(ScSourceLifecycleSnapshotV1 {
            struct_size,
            api_version: SC_API_VERSION_V1,
            phase: phase_value(snapshot.phase),
            reserved0: 0,
            active_generation: snapshot.active_generation.map_or(0, SourceGeneration::get),
            last_generation: snapshot.last_generation,
            reserved: 0,
        });
        SC_OK
    })
}
