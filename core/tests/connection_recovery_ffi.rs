#![cfg(feature = "connection-recovery")]

use std::mem::{align_of, offset_of, size_of};
use std::ptr;

use superconnect_core::{
    sc_connection_recovery_apply_v1, sc_connection_recovery_free_v1, sc_connection_recovery_new_v1,
    sc_connection_recovery_snapshot_v1, ScConnectionRecoveryConfigV1, ScConnectionRecoveryEffectV1,
    ScConnectionRecoveryEventV1, ScConnectionRecoverySnapshotV1, ScConnectionRecoveryV1,
    SC_API_VERSION_V1, SC_BUFFER_TOO_SMALL, SC_CONNECTION_EFFECT_ARM_TIMER,
    SC_CONNECTION_EFFECT_CANCEL_TIMER, SC_CONNECTION_EFFECT_DIAL,
    SC_CONNECTION_EFFECT_NOTIFY_CONNECTED, SC_CONNECTION_EFFECT_NOTIFY_RECOVERING,
    SC_CONNECTION_EFFECT_REFRESH_DISCOVERY, SC_CONNECTION_EFFECT_WAIT_FOR_PATH,
    SC_CONNECTION_EVENT_DIAL_SUCCEEDED, SC_CONNECTION_EVENT_ENDPOINT_OBSERVED,
    SC_CONNECTION_EVENT_PATH_CHANGED, SC_CONNECTION_EVENT_START, SC_CONNECTION_EVENT_TIMER_FIRED,
    SC_CONNECTION_FAILURE_NETWORK_DOWN, SC_CONNECTION_MAX_EFFECTS,
    SC_CONNECTION_PATH_AVAILABLE_WITH_DEFAULT, SC_CONNECTION_PHASE_CONNECTED,
    SC_CONNECTION_PHASE_IDLE, SC_CONNECTION_REASON_INITIAL_CONNECT,
    SC_CONNECTION_REASON_PATH_RESTORED, SC_CONNECTION_ROUTE_PREFERRED,
    SC_CONNECTION_TIMER_RECOVERY_WINDOW, SC_INVALID_ARGUMENT, SC_OK, SC_UNSUPPORTED_VERSION,
};

fn config() -> ScConnectionRecoveryConfigV1 {
    ScConnectionRecoveryConfigV1 {
        struct_size: size_of::<ScConnectionRecoveryConfigV1>() as u32,
        api_version: SC_API_VERSION_V1,
        retry_delay_count: 3,
        reserved: 0,
        recovery_window_ms: 120_000,
        first_request_id: 1,
        retry_delays_ms: [250, 500, 1_000, 0, 0, 0, 0, 0],
    }
}

fn event(event_type: u32) -> ScConnectionRecoveryEventV1 {
    ScConnectionRecoveryEventV1 {
        struct_size: size_of::<ScConnectionRecoveryEventV1>() as u32,
        api_version: SC_API_VERSION_V1,
        event_type,
        value: 0,
        generation: 0,
        endpoint_id: 0,
        attempt_id: 0,
        timer_token: 0,
        session_generation: 0,
        reserved: 0,
    }
}

fn effect_slot() -> ScConnectionRecoveryEffectV1 {
    ScConnectionRecoveryEffectV1 {
        struct_size: 0,
        api_version: 0,
        effect_type: 0,
        value: 0,
        generation: 0,
        endpoint_id: 0,
        attempt_id: 0,
        timer_token: 0,
        session_generation: 0,
        delay_ms: 0,
        reserved: 0,
    }
}

fn snapshot_slot() -> ScConnectionRecoverySnapshotV1 {
    ScConnectionRecoverySnapshotV1 {
        struct_size: size_of::<ScConnectionRecoverySnapshotV1>() as u32,
        api_version: SC_API_VERSION_V1,
        phase: 0,
        path_state: 0,
        path_generation: 0,
        discovery_generation: 0,
        endpoint_id: 0,
        attempt_id: 0,
        retry_timer_token: 0,
        recovery_timer_token: 0,
        session_generation: 0,
        backoff_step: 0,
        reserved: 0,
    }
}

fn new_handle() -> *mut ScConnectionRecoveryV1 {
    let mut handle = ptr::null_mut();
    assert_eq!(
        unsafe { sc_connection_recovery_new_v1(&config(), &mut handle) },
        SC_OK
    );
    assert!(!handle.is_null());
    handle
}

fn apply(
    handle: *mut ScConnectionRecoveryV1,
    event: &ScConnectionRecoveryEventV1,
) -> Vec<ScConnectionRecoveryEffectV1> {
    let mut effects = [effect_slot(); SC_CONNECTION_MAX_EFFECTS as usize];
    let mut count = 0_u32;
    assert_eq!(
        unsafe {
            sc_connection_recovery_apply_v1(
                handle,
                event,
                effects.as_mut_ptr(),
                SC_CONNECTION_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_OK
    );
    effects[..count as usize].to_vec()
}

fn snapshot(handle: *mut ScConnectionRecoveryV1) -> ScConnectionRecoverySnapshotV1 {
    let mut output = snapshot_slot();
    assert_eq!(
        unsafe { sc_connection_recovery_snapshot_v1(handle, &mut output) },
        SC_OK
    );
    output
}

#[test]
fn fixed_width_layout_matches_the_c_contract() {
    assert_eq!(size_of::<ScConnectionRecoveryConfigV1>(), 96);
    assert_eq!(size_of::<ScConnectionRecoveryEventV1>(), 64);
    assert_eq!(size_of::<ScConnectionRecoveryEffectV1>(), 72);
    assert_eq!(size_of::<ScConnectionRecoverySnapshotV1>(), 80);
    let expected_alignment = if cfg!(all(target_pointer_width = "32", not(target_env = "msvc"))) {
        4
    } else {
        8
    };
    assert_eq!(
        align_of::<ScConnectionRecoveryConfigV1>(),
        expected_alignment
    );
    assert_eq!(
        align_of::<ScConnectionRecoveryEventV1>(),
        expected_alignment
    );
    assert_eq!(
        align_of::<ScConnectionRecoveryEffectV1>(),
        expected_alignment
    );
    assert_eq!(
        align_of::<ScConnectionRecoverySnapshotV1>(),
        expected_alignment
    );
    assert_eq!(
        offset_of!(ScConnectionRecoveryConfigV1, retry_delays_ms),
        32
    );
    assert_eq!(offset_of!(ScConnectionRecoveryEventV1, generation), 16);
    assert_eq!(offset_of!(ScConnectionRecoveryEffectV1, delay_ms), 56);
    assert_eq!(offset_of!(ScConnectionRecoverySnapshotV1, backoff_step), 72);
}

#[test]
fn pull_abi_preserves_the_safe_reducer_trace_without_callbacks() {
    let handle = new_handle();
    assert_eq!(snapshot(handle).phase, SC_CONNECTION_PHASE_IDLE);

    let started = apply(handle, &event(SC_CONNECTION_EVENT_START));
    assert_eq!(started.len(), 4);
    assert_eq!(
        started[0].effect_type,
        SC_CONNECTION_EFFECT_NOTIFY_RECOVERING
    );
    assert_eq!(started[0].value, SC_CONNECTION_REASON_INITIAL_CONNECT);
    assert_eq!(started[1].effect_type, SC_CONNECTION_EFFECT_ARM_TIMER);
    assert_eq!(started[1].timer_token, 1);
    assert_eq!(started[1].value, SC_CONNECTION_TIMER_RECOVERY_WINDOW);
    assert_eq!(started[1].delay_ms, 120_000);
    assert_eq!(
        started[2].effect_type,
        SC_CONNECTION_EFFECT_REFRESH_DISCOVERY
    );
    assert_eq!(started[2].generation, 2);
    assert_eq!(started[3].effect_type, SC_CONNECTION_EFFECT_WAIT_FOR_PATH);
    assert_eq!(started[3].generation, 0);

    let mut path = event(SC_CONNECTION_EVENT_PATH_CHANGED);
    path.value = SC_CONNECTION_PATH_AVAILABLE_WITH_DEFAULT;
    path.generation = 1;
    let path_effects = apply(handle, &path);
    assert_eq!(path_effects.len(), 2);
    assert_eq!(
        path_effects[0].effect_type,
        SC_CONNECTION_EFFECT_NOTIFY_RECOVERING
    );
    assert_eq!(path_effects[0].value, SC_CONNECTION_REASON_PATH_RESTORED);
    assert_eq!(
        path_effects[1].effect_type,
        SC_CONNECTION_EFFECT_REFRESH_DISCOVERY
    );
    assert_eq!(path_effects[1].generation, 3);

    let mut endpoint = event(SC_CONNECTION_EVENT_ENDPOINT_OBSERVED);
    endpoint.generation = 3;
    endpoint.endpoint_id = 44;
    let dial = apply(handle, &endpoint);
    assert_eq!(dial.len(), 1);
    assert_eq!(dial[0].effect_type, SC_CONNECTION_EFFECT_DIAL);
    assert_eq!(dial[0].attempt_id, 4);
    assert_eq!(dial[0].endpoint_id, 44);
    assert_eq!(dial[0].value, SC_CONNECTION_ROUTE_PREFERRED);

    let mut succeeded = event(SC_CONNECTION_EVENT_DIAL_SUCCEEDED);
    succeeded.attempt_id = 4;
    let connected = apply(handle, &succeeded);
    assert_eq!(connected.len(), 2);
    assert_eq!(connected[0].effect_type, SC_CONNECTION_EFFECT_CANCEL_TIMER);
    assert_eq!(connected[0].timer_token, 1);
    assert_eq!(
        connected[1].effect_type,
        SC_CONNECTION_EFFECT_NOTIFY_CONNECTED
    );
    assert_eq!(connected[1].session_generation, 4);

    let state = snapshot(handle);
    assert_eq!(state.phase, SC_CONNECTION_PHASE_CONNECTED);
    assert_eq!(state.path_generation, 1);
    assert_eq!(state.discovery_generation, 3);
    assert_eq!(state.endpoint_id, 44);
    assert_eq!(state.session_generation, 4);
    assert_eq!(unsafe { sc_connection_recovery_free_v1(handle) }, SC_OK);
}

#[test]
fn config_and_version_errors_fail_before_allocating_a_handle() {
    let mut handle = ptr::null_mut();
    assert_eq!(
        unsafe { sc_connection_recovery_new_v1(ptr::null(), &mut handle) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_connection_recovery_new_v1(&config(), ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );

    let mut invalid = config();
    invalid.first_request_id = 0;
    assert_eq!(
        unsafe { sc_connection_recovery_new_v1(&invalid, &mut handle) },
        SC_INVALID_ARGUMENT
    );
    invalid = config();
    invalid.retry_delay_count = 0;
    assert_eq!(
        unsafe { sc_connection_recovery_new_v1(&invalid, &mut handle) },
        SC_INVALID_ARGUMENT
    );
    invalid = config();
    invalid.retry_delays_ms[3] = 2_000;
    assert_eq!(
        unsafe { sc_connection_recovery_new_v1(&invalid, &mut handle) },
        SC_INVALID_ARGUMENT
    );
    invalid = config();
    invalid.reserved = 1;
    assert_eq!(
        unsafe { sc_connection_recovery_new_v1(&invalid, &mut handle) },
        SC_INVALID_ARGUMENT
    );
    invalid = config();
    invalid.api_version = 99;
    assert_eq!(
        unsafe { sc_connection_recovery_new_v1(&invalid, &mut handle) },
        SC_UNSUPPORTED_VERSION
    );
    assert!(handle.is_null());
}

#[test]
fn zero_ids_invalid_enums_and_reserved_fields_never_reach_the_reducer() {
    let handle = new_handle();
    let invalid_events = [
        {
            let mut value = event(SC_CONNECTION_EVENT_PATH_CHANGED);
            value.value = SC_CONNECTION_PATH_AVAILABLE_WITH_DEFAULT;
            value
        },
        {
            let mut value = event(SC_CONNECTION_EVENT_ENDPOINT_OBSERVED);
            value.generation = 1;
            value
        },
        event(SC_CONNECTION_EVENT_TIMER_FIRED),
        {
            let mut value = event(SC_CONNECTION_EVENT_PATH_CHANGED);
            value.generation = 1;
            value.value = 99;
            value
        },
        {
            let mut value = event(SC_CONNECTION_EVENT_START);
            value.reserved = 1;
            value
        },
        {
            let mut value = event(SC_CONNECTION_EVENT_START);
            value.value = SC_CONNECTION_FAILURE_NETWORK_DOWN;
            value
        },
    ];

    let mut effects = [effect_slot(); SC_CONNECTION_MAX_EFFECTS as usize];
    for invalid in invalid_events {
        let mut count = 99;
        assert_eq!(
            unsafe {
                sc_connection_recovery_apply_v1(
                    handle,
                    &invalid,
                    effects.as_mut_ptr(),
                    SC_CONNECTION_MAX_EFFECTS,
                    &mut count,
                )
            },
            SC_INVALID_ARGUMENT
        );
        assert_eq!(snapshot(handle).phase, SC_CONNECTION_PHASE_IDLE);
    }
    assert_eq!(unsafe { sc_connection_recovery_free_v1(handle) }, SC_OK);
}

#[test]
fn insufficient_effect_capacity_is_non_mutating_and_reports_the_fixed_bound() {
    let handle = new_handle();
    let mut count = 0_u32;
    assert_eq!(
        unsafe {
            sc_connection_recovery_apply_v1(
                handle,
                &event(SC_CONNECTION_EVENT_START),
                ptr::null_mut(),
                0,
                &mut count,
            )
        },
        SC_BUFFER_TOO_SMALL
    );
    assert_eq!(count, SC_CONNECTION_MAX_EFFECTS);
    assert_eq!(snapshot(handle).phase, SC_CONNECTION_PHASE_IDLE);

    let started = apply(handle, &event(SC_CONNECTION_EVENT_START));
    assert_eq!(started.len(), 4);
    assert_eq!(unsafe { sc_connection_recovery_free_v1(handle) }, SC_OK);
}

#[test]
fn null_misaligned_and_aliased_ranges_fail_closed() {
    let handle = new_handle();
    let mut output = snapshot_slot();
    assert_eq!(
        unsafe { sc_connection_recovery_snapshot_v1(ptr::null_mut(), &mut output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_connection_recovery_snapshot_v1(handle, ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );

    let misaligned_handle = unsafe { handle.cast::<u8>().add(1).cast::<ScConnectionRecoveryV1>() };
    assert_eq!(
        unsafe { sc_connection_recovery_snapshot_v1(misaligned_handle, &mut output) },
        SC_INVALID_ARGUMENT
    );
    let bytes = [0_u8; size_of::<ScConnectionRecoveryEventV1>() + 1];
    let misaligned_event = unsafe { bytes.as_ptr().add(1).cast::<ScConnectionRecoveryEventV1>() };
    let mut effects = [effect_slot(); SC_CONNECTION_MAX_EFFECTS as usize];
    let mut count = 0_u32;
    assert_eq!(
        unsafe {
            sc_connection_recovery_apply_v1(
                handle,
                misaligned_event,
                effects.as_mut_ptr(),
                SC_CONNECTION_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );

    let start = event(SC_CONNECTION_EVENT_START);
    assert_eq!(
        unsafe {
            sc_connection_recovery_apply_v1(
                handle,
                &start,
                (&start as *const ScConnectionRecoveryEventV1)
                    .cast_mut()
                    .cast::<ScConnectionRecoveryEffectV1>(),
                SC_CONNECTION_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_connection_recovery_apply_v1(
                handle,
                &start,
                effects.as_mut_ptr(),
                SC_CONNECTION_MAX_EFFECTS,
                effects.as_mut_ptr().cast::<u32>(),
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(snapshot(handle).phase, SC_CONNECTION_PHASE_IDLE);
    assert_eq!(unsafe { sc_connection_recovery_free_v1(handle) }, SC_OK);
    assert_eq!(
        unsafe { sc_connection_recovery_free_v1(ptr::null_mut()) },
        SC_OK
    );
}

#[repr(C, align(8))]
struct VersionPrefix {
    struct_size: u32,
    api_version: u32,
}

#[test]
fn versioned_event_and_snapshot_prefixes_are_strict() {
    let handle = new_handle();
    let short = VersionPrefix {
        struct_size: size_of::<VersionPrefix>() as u32,
        api_version: SC_API_VERSION_V1,
    };
    let mut effects = [effect_slot(); SC_CONNECTION_MAX_EFFECTS as usize];
    let mut count = 0_u32;
    assert_eq!(
        unsafe {
            sc_connection_recovery_apply_v1(
                handle,
                (&short as *const VersionPrefix).cast::<ScConnectionRecoveryEventV1>(),
                effects.as_mut_ptr(),
                SC_CONNECTION_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );

    let mut wrong = event(SC_CONNECTION_EVENT_START);
    wrong.api_version = 99;
    assert_eq!(
        unsafe {
            sc_connection_recovery_apply_v1(
                handle,
                &wrong,
                effects.as_mut_ptr(),
                SC_CONNECTION_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_UNSUPPORTED_VERSION
    );

    let mut short_output = VersionPrefix {
        struct_size: size_of::<VersionPrefix>() as u32,
        api_version: SC_API_VERSION_V1,
    };
    assert_eq!(
        unsafe {
            sc_connection_recovery_snapshot_v1(
                handle,
                (&mut short_output as *mut VersionPrefix).cast::<ScConnectionRecoverySnapshotV1>(),
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(unsafe { sc_connection_recovery_free_v1(handle) }, SC_OK);
}
