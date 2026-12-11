use std::mem::size_of;
use std::ptr;

use crate::connection_recovery::{
    ConnectionRecoveryConfig, ScConnectionRecovery, MAX_BACKOFF_STEPS, MAX_EFFECTS_PER_EVENT,
};

use super::super::{
    byte_ranges_are_disjoint, checked_byte_range, ffi_guard, pointer_is_aligned,
    versioned_pointer_status, ScStatus, SC_API_VERSION_V1, SC_BUFFER_TOO_SMALL, SC_INTERNAL_ERROR,
    SC_INVALID_ARGUMENT, SC_OK,
};
use super::mapping::{effect_to_ffi, event_from_ffi, path_value, phase_value};
use super::schema::*;

#[repr(C)]
pub struct ScConnectionRecoveryV1 {
    inner: ScConnectionRecovery,
}

fn handle_range(handle: *const ScConnectionRecoveryV1) -> Option<(usize, usize)> {
    checked_byte_range(handle.cast::<u8>(), size_of::<ScConnectionRecoveryV1>())
}

#[no_mangle]
pub unsafe extern "C" fn sc_connection_recovery_new_v1(
    config: *const ScConnectionRecoveryConfigV1,
    output: *mut *mut ScConnectionRecoveryV1,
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
            size_of::<ScConnectionRecoveryConfigV1>(),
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
        let delay_count = config.retry_delay_count as usize;
        if config.reserved != 0
            || delay_count == 0
            || delay_count > MAX_BACKOFF_STEPS
            || config.first_request_id == 0
            || config.retry_delays_ms[delay_count..]
                .iter()
                .any(|delay| *delay != 0)
        {
            return SC_INVALID_ARGUMENT;
        }
        let Ok(safe_config) = ConnectionRecoveryConfig::new(
            &config.retry_delays_ms[..delay_count],
            config.recovery_window_ms,
        ) else {
            return SC_INVALID_ARGUMENT;
        };
        let Ok(inner) =
            ScConnectionRecovery::with_request_seed(safe_config, config.first_request_id)
        else {
            return SC_INVALID_ARGUMENT;
        };
        output.write(Box::into_raw(Box::new(ScConnectionRecoveryV1 { inner })));
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_connection_recovery_free_v1(
    recovery: *mut ScConnectionRecoveryV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if recovery.is_null() {
            return SC_OK;
        }
        if !pointer_is_aligned(recovery) {
            return SC_INVALID_ARGUMENT;
        }
        drop(Box::from_raw(recovery));
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_connection_recovery_apply_v1(
    recovery: *mut ScConnectionRecoveryV1,
    event: *const ScConnectionRecoveryEventV1,
    effects: *mut ScConnectionRecoveryEffectV1,
    effect_capacity: u32,
    effect_count: *mut u32,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if recovery.is_null() || !pointer_is_aligned(recovery) {
            return SC_INVALID_ARGUMENT;
        }
        let status = versioned_pointer_status(event);
        if status != SC_OK {
            return status;
        }
        if effect_count.is_null() || !pointer_is_aligned(effect_count) {
            return SC_INVALID_ARGUMENT;
        }
        let Some(recovery_range) = handle_range(recovery) else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(event_range) =
            checked_byte_range(event.cast::<u8>(), size_of::<ScConnectionRecoveryEventV1>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(count_range) = checked_byte_range(effect_count.cast::<u8>(), size_of::<u32>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[recovery_range, event_range, count_range]) {
            return SC_INVALID_ARGUMENT;
        }
        let Some(event) = event_from_ffi(event.read()) else {
            return SC_INVALID_ARGUMENT;
        };
        if effect_capacity < SC_CONNECTION_MAX_EFFECTS {
            effect_count.write(SC_CONNECTION_MAX_EFFECTS);
            return SC_BUFFER_TOO_SMALL;
        }
        if effects.is_null() || !pointer_is_aligned(effects) {
            return SC_INVALID_ARGUMENT;
        }
        let Some(effects_bytes) =
            size_of::<ScConnectionRecoveryEffectV1>().checked_mul(MAX_EFFECTS_PER_EVENT)
        else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(effects_range) = checked_byte_range(effects.cast::<u8>(), effects_bytes) else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[recovery_range, event_range, effects_range, count_range]) {
            return SC_INVALID_ARGUMENT;
        }

        let emitted = (&mut *recovery).inner.apply(event);
        if emitted.len() > MAX_EFFECTS_PER_EVENT {
            return SC_INTERNAL_ERROR;
        }
        let emitted_count = emitted.len() as u32;
        for (index, effect) in emitted.into_iter().enumerate() {
            effects.add(index).write(effect_to_ffi(effect));
        }
        effect_count.write(emitted_count);
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_connection_recovery_snapshot_v1(
    recovery: *const ScConnectionRecoveryV1,
    output: *mut ScConnectionRecoverySnapshotV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if recovery.is_null() || !pointer_is_aligned(recovery) {
            return SC_INVALID_ARGUMENT;
        }
        let status = versioned_pointer_status(output);
        if status != SC_OK {
            return status;
        }
        let Some(recovery_range) = handle_range(recovery) else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(output_range) = checked_byte_range(
            output.cast::<u8>(),
            size_of::<ScConnectionRecoverySnapshotV1>(),
        ) else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[recovery_range, output_range]) {
            return SC_INVALID_ARGUMENT;
        }
        let struct_size = output.cast::<u32>().read_unaligned();
        let state = (&*recovery).inner.snapshot();
        output.write(ScConnectionRecoverySnapshotV1 {
            struct_size,
            api_version: SC_API_VERSION_V1,
            phase: phase_value(state.phase),
            path_state: path_value(state.path),
            path_generation: state.path_generation.get(),
            discovery_generation: state.discovery_generation.map_or(0, |value| value.get()),
            endpoint_id: state.endpoint.map_or(0, |value| value.get()),
            attempt_id: state.attempt.map_or(0, |value| value.get()),
            retry_timer_token: state.retry_timer.map_or(0, |value| value.get()),
            recovery_timer_token: state.recovery_timer.map_or(0, |value| value.get()),
            session_generation: state.session.map_or(0, |value| value.get()),
            backoff_step: state.backoff_step as u32,
            reserved: 0,
        });
        SC_OK
    })
}
