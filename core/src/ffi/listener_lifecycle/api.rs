use std::mem::size_of;
use std::ptr;

use crate::listener_lifecycle::{
    ListenerLifecycleConfig, ScListenerLifecycle, MAX_LISTENER_BACKOFF_STEPS,
    MAX_LISTENER_EFFECTS_PER_EVENT,
};

use super::super::{
    byte_ranges_are_disjoint, checked_byte_range, ffi_guard, pointer_is_aligned,
    versioned_pointer_status, ScStatus, SC_API_VERSION_V1, SC_BUFFER_TOO_SMALL, SC_INTERNAL_ERROR,
    SC_INVALID_ARGUMENT, SC_OK,
};
use super::mapping::{effect_to_ffi, event_from_ffi, phase_value};
use super::schema::*;

#[repr(C)]
pub struct ScListenerLifecycleV1 {
    inner: ScListenerLifecycle,
}

fn handle_range(handle: *const ScListenerLifecycleV1) -> Option<(usize, usize)> {
    checked_byte_range(handle.cast::<u8>(), size_of::<ScListenerLifecycleV1>())
}

#[no_mangle]
pub unsafe extern "C" fn sc_listener_lifecycle_new_v1(
    config: *const ScListenerLifecycleConfigV1,
    output: *mut *mut ScListenerLifecycleV1,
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
            size_of::<ScListenerLifecycleConfigV1>(),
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
        let config = config.read();
        let count = config.retry_delay_count as usize;
        if config.wired_enabled > 1
            || count == 0
            || count > MAX_LISTENER_BACKOFF_STEPS
            || config.first_operation_id == 0
            || config.reserved != 0
            || config.retry_delays_ms[count..]
                .iter()
                .any(|delay| *delay != 0)
        {
            return SC_INVALID_ARGUMENT;
        }
        let Ok(safe_config) = ListenerLifecycleConfig::new(
            config.wired_enabled != 0,
            &config.retry_delays_ms[..count],
        ) else {
            return SC_INVALID_ARGUMENT;
        };
        let Ok(inner) =
            ScListenerLifecycle::with_operation_seed(safe_config, config.first_operation_id)
        else {
            return SC_INVALID_ARGUMENT;
        };
        output.write(Box::into_raw(Box::new(ScListenerLifecycleV1 { inner })));
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_listener_lifecycle_free_v1(
    lifecycle: *mut ScListenerLifecycleV1,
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
pub unsafe extern "C" fn sc_listener_lifecycle_apply_v1(
    lifecycle: *mut ScListenerLifecycleV1,
    event: *const ScListenerLifecycleEventV1,
    effects: *mut ScListenerLifecycleEffectV1,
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
            checked_byte_range(event.cast::<u8>(), size_of::<ScListenerLifecycleEventV1>())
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
        if effect_capacity < SC_LISTENER_MAX_EFFECTS {
            effect_count.write(SC_LISTENER_MAX_EFFECTS);
            return SC_BUFFER_TOO_SMALL;
        }
        if effects.is_null() || !pointer_is_aligned(effects) {
            return SC_INVALID_ARGUMENT;
        }
        let Some(effects_bytes) =
            size_of::<ScListenerLifecycleEffectV1>().checked_mul(MAX_LISTENER_EFFECTS_PER_EVENT)
        else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(effects_range) = checked_byte_range(effects.cast::<u8>(), effects_bytes) else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[handle_range, event_range, effects_range, count_range]) {
            return SC_INVALID_ARGUMENT;
        }

        let emitted = (&mut *lifecycle).inner.apply(event);
        if emitted.len() > MAX_LISTENER_EFFECTS_PER_EVENT {
            return SC_INTERNAL_ERROR;
        }
        for (index, effect) in emitted.iter().copied().enumerate() {
            effects.add(index).write(effect_to_ffi(effect));
        }
        effect_count.write(emitted.len() as u32);
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_listener_lifecycle_snapshot_v1(
    lifecycle: *const ScListenerLifecycleV1,
    output: *mut ScListenerLifecycleSnapshotV1,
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
            size_of::<ScListenerLifecycleSnapshotV1>(),
        ) else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[handle_range, output_range]) {
            return SC_INVALID_ARGUMENT;
        }
        let struct_size = output.cast::<u32>().read_unaligned();
        let state = (&*lifecycle).inner.snapshot();
        output.write(ScListenerLifecycleSnapshotV1 {
            struct_size,
            api_version: SC_API_VERSION_V1,
            running: u32::from(state.running),
            wired_enabled: u32::from(state.wired_enabled),
            wireless_observation_generation: state.wireless_observation_generation.get(),
            wireless_endpoint_generation: state
                .wireless_endpoint_generation
                .map_or(0, |value| value.get()),
            wired_phase: phase_value(state.wired.phase),
            wireless_phase: phase_value(state.wireless.phase),
            wired_attempt_id: state.wired.attempt.map_or(0, |value| value.get()),
            wireless_attempt_id: state.wireless.attempt.map_or(0, |value| value.get()),
            wired_retry_token: state.wired.retry_timer.map_or(0, |value| value.get()),
            wireless_retry_token: state.wireless.retry_timer.map_or(0, |value| value.get()),
            wired_backoff_step: state.wired.backoff_step as u32,
            wireless_backoff_step: state.wireless.backoff_step as u32,
            next_operation_id: state.next_operation_id,
            reserved: 0,
        });
        SC_OK
    })
}
