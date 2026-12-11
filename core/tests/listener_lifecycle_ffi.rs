use std::mem::{align_of, offset_of, size_of};
use std::ptr;

use superconnect_core::*;

fn config() -> ScListenerLifecycleConfigV1 {
    ScListenerLifecycleConfigV1 {
        struct_size: size_of::<ScListenerLifecycleConfigV1>() as u32,
        api_version: SC_API_VERSION_V1,
        wired_enabled: 0,
        retry_delay_count: 3,
        first_operation_id: 100,
        retry_delays_ms: [10, 20, 40, 0, 0, 0, 0, 0],
        reserved: 0,
    }
}

fn event(event_type: u32) -> ScListenerLifecycleEventV1 {
    ScListenerLifecycleEventV1 {
        struct_size: size_of::<ScListenerLifecycleEventV1>() as u32,
        api_version: SC_API_VERSION_V1,
        event_type,
        route: SC_LISTENER_ROUTE_NONE,
        endpoint_generation: 0,
        attempt_id: 0,
        timer_token: 0,
        reserved: 0,
    }
}

fn effect_slot() -> ScListenerLifecycleEffectV1 {
    ScListenerLifecycleEffectV1 {
        struct_size: 0,
        api_version: 0,
        effect_type: 0,
        route: 0,
        status: 0,
        backoff_step: 0,
        endpoint_generation: 0,
        attempt_id: 0,
        timer_token: 0,
        delay_ms: 0,
        reserved: 0,
    }
}

fn snapshot_slot() -> ScListenerLifecycleSnapshotV1 {
    ScListenerLifecycleSnapshotV1 {
        struct_size: size_of::<ScListenerLifecycleSnapshotV1>() as u32,
        api_version: SC_API_VERSION_V1,
        running: 0,
        wired_enabled: 0,
        wireless_observation_generation: 0,
        wireless_endpoint_generation: 0,
        wired_phase: 0,
        wireless_phase: 0,
        wired_attempt_id: 0,
        wireless_attempt_id: 0,
        wired_retry_token: 0,
        wireless_retry_token: 0,
        wired_backoff_step: 0,
        wireless_backoff_step: 0,
        next_operation_id: 0,
        reserved: 0,
    }
}

fn new_handle() -> *mut ScListenerLifecycleV1 {
    let mut handle = ptr::null_mut();
    assert_eq!(
        unsafe { sc_listener_lifecycle_new_v1(&config(), &mut handle) },
        SC_OK
    );
    assert!(!handle.is_null());
    handle
}

fn apply(
    handle: *mut ScListenerLifecycleV1,
    event: &ScListenerLifecycleEventV1,
) -> Vec<ScListenerLifecycleEffectV1> {
    let mut effects = [effect_slot(); SC_LISTENER_MAX_EFFECTS as usize];
    let mut count = 0;
    assert_eq!(
        unsafe {
            sc_listener_lifecycle_apply_v1(
                handle,
                event,
                effects.as_mut_ptr(),
                SC_LISTENER_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_OK
    );
    effects[..count as usize].to_vec()
}

fn snapshot(handle: *mut ScListenerLifecycleV1) -> ScListenerLifecycleSnapshotV1 {
    let mut output = snapshot_slot();
    assert_eq!(
        unsafe { sc_listener_lifecycle_snapshot_v1(handle, &mut output) },
        SC_OK
    );
    output
}

#[test]
fn stable_layout_matches_c_contract() {
    assert_eq!(size_of::<ScListenerLifecycleConfigV1>(), 96);
    assert_eq!(size_of::<ScListenerLifecycleEventV1>(), 48);
    assert_eq!(size_of::<ScListenerLifecycleEffectV1>(), 64);
    assert_eq!(size_of::<ScListenerLifecycleSnapshotV1>(), 96);
    assert_eq!(align_of::<ScListenerLifecycleConfigV1>(), 8);
    assert_eq!(align_of::<ScListenerLifecycleEventV1>(), 8);
    assert_eq!(align_of::<ScListenerLifecycleEffectV1>(), 8);
    assert_eq!(align_of::<ScListenerLifecycleSnapshotV1>(), 8);
    assert_eq!(offset_of!(ScListenerLifecycleConfigV1, retry_delays_ms), 24);
    assert_eq!(
        offset_of!(ScListenerLifecycleEventV1, endpoint_generation),
        16
    );
    assert_eq!(
        offset_of!(ScListenerLifecycleEffectV1, endpoint_generation),
        24
    );
    assert_eq!(
        offset_of!(ScListenerLifecycleSnapshotV1, wired_attempt_id),
        40
    );
    assert_eq!(
        offset_of!(ScListenerLifecycleSnapshotV1, next_operation_id),
        80
    );
}

#[test]
fn endpoint_generation_stale_bind_and_retry_are_pull_driven() {
    let handle = new_handle();
    let started = apply(handle, &event(SC_LISTENER_EVENT_APP_STARTED));
    assert_eq!(started.len(), 2);
    assert_eq!(started[0].effect_type, SC_LISTENER_EFFECT_STATUS);
    assert_eq!(started[0].status, SC_LISTENER_STATUS_APP_STARTED);
    assert_eq!(started[1].status, SC_LISTENER_STATUS_ENDPOINT_UNAVAILABLE);

    let mut available = event(SC_LISTENER_EVENT_WIRELESS_ENDPOINT_AVAILABLE);
    available.route = SC_LISTENER_ROUTE_WIRELESS;
    available.endpoint_generation = 10;
    let first = apply(handle, &available);
    assert_eq!(first[0].effect_type, SC_LISTENER_EFFECT_START_LISTENER);
    assert_eq!(first[0].attempt_id, 100);
    assert_eq!(first[0].endpoint_generation, 10);

    let mut changed = event(SC_LISTENER_EVENT_WIRELESS_ENDPOINT_CHANGED);
    changed.route = SC_LISTENER_ROUTE_WIRELESS;
    changed.endpoint_generation = 11;
    let second = apply(handle, &changed);
    assert_eq!(second[0].effect_type, SC_LISTENER_EFFECT_STOP_LISTENER);
    assert_eq!(second[0].attempt_id, 100);
    assert_eq!(second[1].effect_type, SC_LISTENER_EFFECT_START_LISTENER);
    assert_eq!(second[1].attempt_id, 101);

    let mut stale = event(SC_LISTENER_EVENT_BIND_SUCCEEDED);
    stale.route = SC_LISTENER_ROUTE_WIRELESS;
    stale.attempt_id = 100;
    assert!(apply(handle, &stale).is_empty());
    stale.event_type = SC_LISTENER_EVENT_BIND_FAILED;
    assert!(apply(handle, &stale).is_empty());

    let mut failed = event(SC_LISTENER_EVENT_BIND_FAILED);
    failed.route = SC_LISTENER_ROUTE_WIRELESS;
    failed.attempt_id = 101;
    let retry = apply(handle, &failed);
    assert_eq!(retry[0].effect_type, SC_LISTENER_EFFECT_ARM_TIMER);
    assert_eq!(retry[0].timer_token, 102);
    assert_eq!(retry[0].delay_ms, 10);
    assert_eq!(
        snapshot(handle).wireless_phase,
        SC_LISTENER_PHASE_WAITING_RETRY
    );

    let stopped = apply(handle, &event(SC_LISTENER_EVENT_APP_STOPPED));
    assert!(stopped.iter().any(|effect| {
        effect.effect_type == SC_LISTENER_EFFECT_CANCEL_TIMER && effect.timer_token == 102
    }));
    let mut late_timer = event(SC_LISTENER_EVENT_TIMER_FIRED);
    late_timer.route = SC_LISTENER_ROUTE_WIRELESS;
    late_timer.timer_token = 102;
    assert!(apply(handle, &late_timer).is_empty());
    assert_eq!(unsafe { sc_listener_lifecycle_free_v1(handle) }, SC_OK);
}

#[test]
fn invalid_records_and_small_capacity_do_not_advance_state() {
    let handle = new_handle();
    let mut count = 77;
    assert_eq!(
        unsafe {
            sc_listener_lifecycle_apply_v1(
                handle,
                &event(SC_LISTENER_EVENT_APP_STARTED),
                ptr::null_mut(),
                0,
                &mut count,
            )
        },
        SC_BUFFER_TOO_SMALL
    );
    assert_eq!(count, SC_LISTENER_MAX_EFFECTS);
    assert_eq!(snapshot(handle).running, 0);

    let mut invalid = event(SC_LISTENER_EVENT_APP_STARTED);
    invalid.attempt_id = 1;
    let before = snapshot(handle);
    let mut effects = [effect_slot(); SC_LISTENER_MAX_EFFECTS as usize];
    assert_eq!(
        unsafe {
            sc_listener_lifecycle_apply_v1(
                handle,
                &invalid,
                effects.as_mut_ptr(),
                SC_LISTENER_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(snapshot(handle), before);

    let mut wrong_version = event(SC_LISTENER_EVENT_APP_STARTED);
    wrong_version.api_version += 1;
    assert_eq!(
        unsafe {
            sc_listener_lifecycle_apply_v1(
                handle,
                &wrong_version,
                effects.as_mut_ptr(),
                SC_LISTENER_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_UNSUPPORTED_VERSION
    );
    assert_eq!(snapshot(handle), before);
    assert_eq!(unsafe { sc_listener_lifecycle_free_v1(handle) }, SC_OK);
}

#[test]
fn constructor_rejects_unbounded_or_noncanonical_configuration() {
    for mutate in [
        |value: &mut ScListenerLifecycleConfigV1| value.wired_enabled = 2,
        |value: &mut ScListenerLifecycleConfigV1| value.retry_delay_count = 0,
        |value: &mut ScListenerLifecycleConfigV1| value.first_operation_id = 0,
        |value: &mut ScListenerLifecycleConfigV1| value.reserved = 1,
        |value: &mut ScListenerLifecycleConfigV1| value.retry_delays_ms[7] = 1,
    ] {
        let mut value = config();
        mutate(&mut value);
        let mut handle = ptr::dangling_mut::<ScListenerLifecycleV1>();
        assert_eq!(
            unsafe { sc_listener_lifecycle_new_v1(&value, &mut handle) },
            SC_INVALID_ARGUMENT
        );
        assert!(handle.is_null());
    }
}

#[test]
fn pointers_must_be_aligned_disjoint_and_versioned() {
    let handle = new_handle();
    let start = event(SC_LISTENER_EVENT_APP_STARTED);
    let mut count = 0_u32;
    assert_eq!(
        unsafe {
            sc_listener_lifecycle_apply_v1(
                handle,
                &start,
                handle.cast::<ScListenerLifecycleEffectV1>(),
                SC_LISTENER_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );

    let bytes = [0_u8; size_of::<ScListenerLifecycleEventV1>() + 1];
    let misaligned = unsafe { bytes.as_ptr().add(1).cast::<ScListenerLifecycleEventV1>() };
    let mut effects = [effect_slot(); SC_LISTENER_MAX_EFFECTS as usize];
    assert_eq!(
        unsafe {
            sc_listener_lifecycle_apply_v1(
                handle,
                misaligned,
                effects.as_mut_ptr(),
                SC_LISTENER_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(snapshot(handle).running, 0);
    assert_eq!(
        unsafe { sc_listener_lifecycle_free_v1(ptr::null_mut()) },
        SC_OK
    );
    assert_eq!(unsafe { sc_listener_lifecycle_free_v1(handle) }, SC_OK);
}
