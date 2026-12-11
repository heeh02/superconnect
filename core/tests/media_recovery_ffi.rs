use std::mem::{align_of, offset_of, size_of};
use std::ptr;

use superconnect_core::{
    sc_media_recovery_apply_v1, sc_media_recovery_free_v1, sc_media_recovery_new_v1,
    sc_media_recovery_snapshot_v1, ScMediaRecoveryConfigV1, ScMediaRecoveryEffectV1,
    ScMediaRecoveryEventV1, ScMediaRecoverySnapshotV1, ScMediaRecoveryV1, SC_API_VERSION_V1,
    SC_BUFFER_TOO_SMALL, SC_INVALID_ARGUMENT, SC_MEDIA_RECOVERY_BARRIER_RECEIVER_ACCEPTANCE,
    SC_MEDIA_RECOVERY_BARRIER_RECEIVER_OUTPUT, SC_MEDIA_RECOVERY_EFFECT_ARM_TIMEOUT,
    SC_MEDIA_RECOVERY_EFFECT_CANCEL_TIMEOUT, SC_MEDIA_RECOVERY_EFFECT_FALLBACK_RELIABLE,
    SC_MEDIA_RECOVERY_EFFECT_NOTIFY_RECOVERED, SC_MEDIA_RECOVERY_EFFECT_PAUSE_AUXILIARY,
    SC_MEDIA_RECOVERY_EFFECT_REQUEST_RELIABLE_ANCHOR, SC_MEDIA_RECOVERY_EFFECT_RESUME_AUXILIARY,
    SC_MEDIA_RECOVERY_EFFECT_SUBMIT_RELIABLE_ANCHOR, SC_MEDIA_RECOVERY_EVENT_ANCHOR_PREPARED,
    SC_MEDIA_RECOVERY_EVENT_LOCAL_SUBMITTED, SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED,
    SC_MEDIA_RECOVERY_EVENT_RECEIVER_ACCEPTED, SC_MEDIA_RECOVERY_EVENT_RECEIVER_OUTPUT,
    SC_MEDIA_RECOVERY_EVENT_ROUTE_UNAVAILABLE, SC_MEDIA_RECOVERY_EVENT_STREAM_GENERATION_CHANGED,
    SC_MEDIA_RECOVERY_EVENT_TIMEOUT, SC_MEDIA_RECOVERY_FALLBACK_ATTEMPTS_EXHAUSTED,
    SC_MEDIA_RECOVERY_FALLBACK_ROUTE_UNAVAILABLE, SC_MEDIA_RECOVERY_MAX_EFFECTS,
    SC_MEDIA_RECOVERY_STATE_ACTIVE, SC_MEDIA_RECOVERY_STATE_ANCHOR_REQUESTED,
    SC_MEDIA_RECOVERY_STATE_AWAITING_ANCHOR_OUTPUT,
    SC_MEDIA_RECOVERY_STATE_AWAITING_LOCAL_SUBMISSION,
    SC_MEDIA_RECOVERY_STATE_AWAITING_RECEIVER_ACCEPTANCE,
    SC_MEDIA_RECOVERY_STATE_FALLBACK_RELIABLE, SC_OK, SC_UNSUPPORTED_VERSION,
};

fn config(barrier: u32, max_attempts: u32) -> ScMediaRecoveryConfigV1 {
    ScMediaRecoveryConfigV1 {
        struct_size: size_of::<ScMediaRecoveryConfigV1>() as u32,
        api_version: SC_API_VERSION_V1,
        barrier,
        max_attempts,
        stream_generation: 11,
        first_recovery_id: 100,
        first_timer_id: 200,
        reserved: 0,
    }
}

fn event(event_type: u32, generation: u64) -> ScMediaRecoveryEventV1 {
    ScMediaRecoveryEventV1 {
        struct_size: size_of::<ScMediaRecoveryEventV1>() as u32,
        api_version: SC_API_VERSION_V1,
        event_type,
        reserved_u32: 0,
        generation,
        recovery_id: 0,
        timer_id: 0,
        source_frame_id: 0,
        reserved: 0,
    }
}

fn anchor_event(
    event_type: u32,
    generation: u64,
    recovery_id: u64,
    source_frame_id: u64,
) -> ScMediaRecoveryEventV1 {
    ScMediaRecoveryEventV1 {
        recovery_id,
        source_frame_id,
        ..event(event_type, generation)
    }
}

fn blank_effect() -> ScMediaRecoveryEffectV1 {
    ScMediaRecoveryEffectV1 {
        struct_size: 0,
        api_version: 0,
        effect_type: 0,
        value: 0,
        generation: 0,
        recovery_id: 0,
        timer_id: 0,
        source_frame_id: 0,
        reserved: 0,
    }
}

fn snapshot_slot() -> ScMediaRecoverySnapshotV1 {
    ScMediaRecoverySnapshotV1 {
        struct_size: size_of::<ScMediaRecoverySnapshotV1>() as u32,
        api_version: SC_API_VERSION_V1,
        state: u32::MAX,
        auxiliary_active: u32::MAX,
        generation: u64::MAX,
        recovery_id: u64::MAX,
        timer_id: u64::MAX,
        source_frame_id: u64::MAX,
        attempt: u32::MAX,
        reserved: 0,
    }
}

fn new_handle(input: &ScMediaRecoveryConfigV1) -> *mut ScMediaRecoveryV1 {
    let mut handle = ptr::null_mut();
    assert_eq!(
        unsafe { sc_media_recovery_new_v1(input, &mut handle) },
        SC_OK
    );
    assert!(!handle.is_null());
    handle
}

fn apply(
    handle: *mut ScMediaRecoveryV1,
    input: &ScMediaRecoveryEventV1,
) -> Vec<ScMediaRecoveryEffectV1> {
    let mut effects = [blank_effect(); SC_MEDIA_RECOVERY_MAX_EFFECTS as usize];
    let mut count = u32::MAX;
    assert_eq!(
        unsafe {
            sc_media_recovery_apply_v1(
                handle,
                input,
                effects.as_mut_ptr(),
                SC_MEDIA_RECOVERY_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_OK
    );
    effects[..count as usize].to_vec()
}

fn snapshot(handle: *const ScMediaRecoveryV1) -> ScMediaRecoverySnapshotV1 {
    let mut output = snapshot_slot();
    assert_eq!(
        unsafe { sc_media_recovery_snapshot_v1(handle, &mut output) },
        SC_OK
    );
    output
}

#[test]
fn media_recovery_ffi_layout_is_fixed_width() {
    assert_eq!(size_of::<ScMediaRecoveryConfigV1>(), 48);
    assert_eq!(size_of::<ScMediaRecoveryEventV1>(), 56);
    assert_eq!(size_of::<ScMediaRecoveryEffectV1>(), 56);
    assert_eq!(size_of::<ScMediaRecoverySnapshotV1>(), 56);
    let expected_alignment = if cfg!(all(target_pointer_width = "32", not(target_env = "msvc"))) {
        4
    } else {
        8
    };
    assert_eq!(align_of::<ScMediaRecoveryConfigV1>(), expected_alignment);
    assert_eq!(align_of::<ScMediaRecoveryEventV1>(), expected_alignment);
    assert_eq!(align_of::<ScMediaRecoveryEffectV1>(), expected_alignment);
    assert_eq!(align_of::<ScMediaRecoverySnapshotV1>(), expected_alignment);
    assert_eq!(offset_of!(ScMediaRecoveryConfigV1, stream_generation), 16);
    assert_eq!(offset_of!(ScMediaRecoveryEventV1, generation), 16);
    assert_eq!(offset_of!(ScMediaRecoveryEventV1, source_frame_id), 40);
    assert_eq!(offset_of!(ScMediaRecoveryEffectV1, timer_id), 32);
    assert_eq!(offset_of!(ScMediaRecoverySnapshotV1, attempt), 48);
}

#[test]
fn acceptance_barrier_preserves_reliable_anchor_and_receiver_completion_order() {
    let handle = new_handle(&config(SC_MEDIA_RECOVERY_BARRIER_RECEIVER_ACCEPTANCE, 3));
    let initial = snapshot(handle);
    assert_eq!(initial.state, SC_MEDIA_RECOVERY_STATE_ACTIVE);
    assert_eq!((initial.generation, initial.auxiliary_active), (11, 1));

    let started = apply(handle, &event(SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED, 11));
    assert_eq!(started.len(), 3);
    assert_eq!(started[0].struct_size, 56);
    assert_eq!(started[0].api_version, SC_API_VERSION_V1);
    assert_eq!(
        started[0].effect_type,
        SC_MEDIA_RECOVERY_EFFECT_PAUSE_AUXILIARY
    );
    assert_eq!((started[0].generation, started[0].recovery_id), (11, 100));
    assert_eq!(
        started[1].effect_type,
        SC_MEDIA_RECOVERY_EFFECT_REQUEST_RELIABLE_ANCHOR
    );
    assert_eq!(started[1].value, 1);
    assert_eq!(started[2].effect_type, SC_MEDIA_RECOVERY_EFFECT_ARM_TIMEOUT);
    assert_eq!((started[2].value, started[2].timer_id), (1, 200));
    assert_eq!(
        snapshot(handle).state,
        SC_MEDIA_RECOVERY_STATE_ANCHOR_REQUESTED
    );

    let prepared = apply(
        handle,
        &anchor_event(SC_MEDIA_RECOVERY_EVENT_ANCHOR_PREPARED, 11, 100, 500),
    );
    assert_eq!(prepared.len(), 1);
    assert_eq!(
        prepared[0].effect_type,
        SC_MEDIA_RECOVERY_EFFECT_SUBMIT_RELIABLE_ANCHOR
    );
    assert_eq!(
        (prepared[0].recovery_id, prepared[0].source_frame_id),
        (100, 500)
    );
    assert_eq!(
        snapshot(handle).state,
        SC_MEDIA_RECOVERY_STATE_AWAITING_LOCAL_SUBMISSION
    );

    assert!(apply(
        handle,
        &anchor_event(SC_MEDIA_RECOVERY_EVENT_LOCAL_SUBMITTED, 11, 100, 500),
    )
    .is_empty());
    assert_eq!(
        snapshot(handle).state,
        SC_MEDIA_RECOVERY_STATE_AWAITING_RECEIVER_ACCEPTANCE
    );

    assert!(apply(
        handle,
        &anchor_event(SC_MEDIA_RECOVERY_EVENT_RECEIVER_ACCEPTED, 11, 100, 501),
    )
    .is_empty());
    let recovered = apply(
        handle,
        &anchor_event(SC_MEDIA_RECOVERY_EVENT_RECEIVER_ACCEPTED, 11, 100, 500),
    );
    assert_eq!(recovered.len(), 3);
    assert_eq!(
        recovered[0].effect_type,
        SC_MEDIA_RECOVERY_EFFECT_CANCEL_TIMEOUT
    );
    assert_eq!(recovered[0].timer_id, 200);
    assert_eq!(
        recovered[1].effect_type,
        SC_MEDIA_RECOVERY_EFFECT_RESUME_AUXILIARY
    );
    assert_eq!(recovered[1].source_frame_id, 500);
    assert_eq!(
        recovered[2].effect_type,
        SC_MEDIA_RECOVERY_EFFECT_NOTIFY_RECOVERED
    );
    assert_eq!(snapshot(handle).state, SC_MEDIA_RECOVERY_STATE_ACTIVE);
    assert_eq!(unsafe { sc_media_recovery_free_v1(handle) }, SC_OK);
}

#[test]
fn output_barrier_waits_for_the_matching_receiver_output() {
    let handle = new_handle(&config(SC_MEDIA_RECOVERY_BARRIER_RECEIVER_OUTPUT, 2));
    apply(handle, &event(SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED, 11));
    apply(
        handle,
        &anchor_event(SC_MEDIA_RECOVERY_EVENT_ANCHOR_PREPARED, 11, 100, 600),
    );
    assert!(apply(
        handle,
        &anchor_event(SC_MEDIA_RECOVERY_EVENT_LOCAL_SUBMITTED, 11, 100, 600),
    )
    .is_empty());
    assert!(apply(
        handle,
        &anchor_event(SC_MEDIA_RECOVERY_EVENT_RECEIVER_ACCEPTED, 11, 100, 600),
    )
    .is_empty());
    let waiting = snapshot(handle);
    assert_eq!(
        waiting.state,
        SC_MEDIA_RECOVERY_STATE_AWAITING_ANCHOR_OUTPUT
    );
    assert_eq!(waiting.auxiliary_active, 0);

    assert!(apply(
        handle,
        &anchor_event(SC_MEDIA_RECOVERY_EVENT_RECEIVER_OUTPUT, 11, 101, 600),
    )
    .is_empty());
    let recovered = apply(
        handle,
        &anchor_event(SC_MEDIA_RECOVERY_EVENT_RECEIVER_OUTPUT, 11, 100, 600),
    );
    assert_eq!(recovered.len(), 3);
    assert_eq!(
        recovered[1].effect_type,
        SC_MEDIA_RECOVERY_EFFECT_RESUME_AUXILIARY
    );
    assert_eq!(snapshot(handle).state, SC_MEDIA_RECOVERY_STATE_ACTIVE);
    assert_eq!(unsafe { sc_media_recovery_free_v1(handle) }, SC_OK);
}

#[test]
fn timeout_generation_change_and_route_fallback_project_exact_effects() {
    let handle = new_handle(&config(SC_MEDIA_RECOVERY_BARRIER_RECEIVER_ACCEPTANCE, 2));
    apply(handle, &event(SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED, 11));
    let mut timeout = event(SC_MEDIA_RECOVERY_EVENT_TIMEOUT, 11);
    timeout.recovery_id = 100;
    timeout.timer_id = 200;
    let retry = apply(handle, &timeout);
    assert_eq!(retry.len(), 2);
    assert_eq!(
        retry[0].effect_type,
        SC_MEDIA_RECOVERY_EFFECT_REQUEST_RELIABLE_ANCHOR
    );
    assert_eq!(retry[0].value, 2);
    assert_eq!(retry[1].effect_type, SC_MEDIA_RECOVERY_EFFECT_ARM_TIMEOUT);
    assert_eq!((retry[1].value, retry[1].timer_id), (2, 201));
    assert!(apply(handle, &timeout).is_empty());
    timeout.timer_id = 201;
    let fallback = apply(handle, &timeout);
    assert_eq!(fallback.len(), 1);
    assert_eq!(
        fallback[0].effect_type,
        SC_MEDIA_RECOVERY_EFFECT_FALLBACK_RELIABLE
    );
    assert_eq!(
        fallback[0].value,
        SC_MEDIA_RECOVERY_FALLBACK_ATTEMPTS_EXHAUSTED
    );
    assert_eq!(fallback[0].recovery_id, 100);
    assert_eq!(
        snapshot(handle).state,
        SC_MEDIA_RECOVERY_STATE_FALLBACK_RELIABLE
    );
    assert_eq!(unsafe { sc_media_recovery_free_v1(handle) }, SC_OK);

    let generation_handle = new_handle(&config(SC_MEDIA_RECOVERY_BARRIER_RECEIVER_ACCEPTANCE, 2));
    apply(
        generation_handle,
        &event(SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED, 11),
    );
    let cancelled = apply(
        generation_handle,
        &event(SC_MEDIA_RECOVERY_EVENT_STREAM_GENERATION_CHANGED, 12),
    );
    assert_eq!(cancelled.len(), 1);
    assert_eq!(
        cancelled[0].effect_type,
        SC_MEDIA_RECOVERY_EFFECT_CANCEL_TIMEOUT
    );
    assert_eq!((cancelled[0].generation, cancelled[0].timer_id), (11, 200));
    assert_eq!(snapshot(generation_handle).generation, 12);
    assert_eq!(
        unsafe { sc_media_recovery_free_v1(generation_handle) },
        SC_OK
    );

    let route_handle = new_handle(&config(SC_MEDIA_RECOVERY_BARRIER_RECEIVER_ACCEPTANCE, 2));
    let route = apply(
        route_handle,
        &event(SC_MEDIA_RECOVERY_EVENT_ROUTE_UNAVAILABLE, 11),
    );
    assert_eq!(route.len(), 1);
    assert_eq!(
        route[0].effect_type,
        SC_MEDIA_RECOVERY_EFFECT_FALLBACK_RELIABLE
    );
    assert_eq!(route[0].value, SC_MEDIA_RECOVERY_FALLBACK_ROUTE_UNAVAILABLE);
    assert_eq!(route[0].recovery_id, 0);
    assert_eq!(unsafe { sc_media_recovery_free_v1(route_handle) }, SC_OK);
}

#[test]
fn short_effect_capacity_reports_three_without_advancing() {
    let handle = new_handle(&config(SC_MEDIA_RECOVERY_BARRIER_RECEIVER_ACCEPTANCE, 3));
    let mut count = u32::MAX;
    assert_eq!(
        unsafe {
            sc_media_recovery_apply_v1(
                handle,
                &event(SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED, 11),
                ptr::null_mut(),
                SC_MEDIA_RECOVERY_MAX_EFFECTS - 1,
                &mut count,
            )
        },
        SC_BUFFER_TOO_SMALL
    );
    assert_eq!(count, SC_MEDIA_RECOVERY_MAX_EFFECTS);
    assert_eq!(snapshot(handle).state, SC_MEDIA_RECOVERY_STATE_ACTIVE);
    let effects = apply(handle, &event(SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED, 11));
    assert_eq!(effects[0].recovery_id, 100);
    assert_eq!(unsafe { sc_media_recovery_free_v1(handle) }, SC_OK);
}

#[test]
fn zero_ids_invalid_enums_partial_tuples_and_reserved_fail_closed() {
    let mut handle = ptr::null_mut();
    let invalid_configs = [
        config(0, 3),
        config(3, 3),
        config(SC_MEDIA_RECOVERY_BARRIER_RECEIVER_ACCEPTANCE, 0),
        config(SC_MEDIA_RECOVERY_BARRIER_RECEIVER_ACCEPTANCE, 9),
        ScMediaRecoveryConfigV1 {
            stream_generation: 0,
            ..config(SC_MEDIA_RECOVERY_BARRIER_RECEIVER_ACCEPTANCE, 3)
        },
        ScMediaRecoveryConfigV1 {
            first_recovery_id: 0,
            ..config(SC_MEDIA_RECOVERY_BARRIER_RECEIVER_ACCEPTANCE, 3)
        },
        ScMediaRecoveryConfigV1 {
            first_timer_id: 0,
            ..config(SC_MEDIA_RECOVERY_BARRIER_RECEIVER_ACCEPTANCE, 3)
        },
        ScMediaRecoveryConfigV1 {
            reserved: 1,
            ..config(SC_MEDIA_RECOVERY_BARRIER_RECEIVER_ACCEPTANCE, 3)
        },
    ];
    for invalid in invalid_configs {
        assert_eq!(
            unsafe { sc_media_recovery_new_v1(&invalid, &mut handle) },
            SC_INVALID_ARGUMENT
        );
        assert!(handle.is_null());
    }

    let handle = new_handle(&config(SC_MEDIA_RECOVERY_BARRIER_RECEIVER_ACCEPTANCE, 3));
    let invalid_events = [
        event(SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED, 0),
        event(0, 11),
        event(9, 11),
        anchor_event(SC_MEDIA_RECOVERY_EVENT_ANCHOR_PREPARED, 11, 0, 1),
        anchor_event(SC_MEDIA_RECOVERY_EVENT_LOCAL_SUBMITTED, 11, 1, 0),
        {
            let mut value = anchor_event(SC_MEDIA_RECOVERY_EVENT_RECEIVER_ACCEPTED, 11, 1, 2);
            value.timer_id = 3;
            value
        },
        {
            let mut value = event(SC_MEDIA_RECOVERY_EVENT_TIMEOUT, 11);
            value.recovery_id = 1;
            value
        },
        {
            let mut value = event(SC_MEDIA_RECOVERY_EVENT_TIMEOUT, 11);
            value.recovery_id = 1;
            value.timer_id = 2;
            value.source_frame_id = 3;
            value
        },
        {
            let mut value = event(SC_MEDIA_RECOVERY_EVENT_STREAM_GENERATION_CHANGED, 12);
            value.recovery_id = 1;
            value
        },
        {
            let mut value = event(SC_MEDIA_RECOVERY_EVENT_ROUTE_UNAVAILABLE, 11);
            value.reserved_u32 = 1;
            value
        },
        {
            let mut value = event(SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED, 11);
            value.reserved = 1;
            value
        },
    ];
    let mut effects = [blank_effect(); SC_MEDIA_RECOVERY_MAX_EFFECTS as usize];
    for invalid in invalid_events {
        let mut count = u32::MAX;
        assert_eq!(
            unsafe {
                sc_media_recovery_apply_v1(
                    handle,
                    &invalid,
                    effects.as_mut_ptr(),
                    SC_MEDIA_RECOVERY_MAX_EFFECTS,
                    &mut count,
                )
            },
            SC_INVALID_ARGUMENT
        );
        assert_eq!(count, 0);
        assert_eq!(snapshot(handle).state, SC_MEDIA_RECOVERY_STATE_ACTIVE);
    }
    assert_eq!(unsafe { sc_media_recovery_free_v1(handle) }, SC_OK);
}

#[repr(C, align(8))]
struct VersionPrefix {
    struct_size: u32,
    api_version: u32,
}

#[repr(C)]
struct OversizedConfig {
    known: ScMediaRecoveryConfigV1,
    future: u64,
}

#[repr(C)]
struct OversizedEvent {
    known: ScMediaRecoveryEventV1,
    future: u64,
}

#[repr(C)]
struct OversizedSnapshot {
    known: ScMediaRecoverySnapshotV1,
    future: u64,
}

#[test]
fn versioned_prefixes_reject_short_wrong_and_preserve_extensions() {
    let short = VersionPrefix {
        struct_size: size_of::<VersionPrefix>() as u32,
        api_version: SC_API_VERSION_V1,
    };
    let mut handle = ptr::null_mut();
    assert_eq!(
        unsafe {
            sc_media_recovery_new_v1(
                (&short as *const VersionPrefix).cast::<ScMediaRecoveryConfigV1>(),
                &mut handle,
            )
        },
        SC_INVALID_ARGUMENT
    );
    let mut wrong = config(SC_MEDIA_RECOVERY_BARRIER_RECEIVER_ACCEPTANCE, 3);
    wrong.api_version = 99;
    assert_eq!(
        unsafe { sc_media_recovery_new_v1(&wrong, &mut handle) },
        SC_UNSUPPORTED_VERSION
    );

    let long_config = OversizedConfig {
        known: ScMediaRecoveryConfigV1 {
            struct_size: size_of::<OversizedConfig>() as u32,
            ..config(SC_MEDIA_RECOVERY_BARRIER_RECEIVER_ACCEPTANCE, 3)
        },
        future: 0x1122_3344_5566_7788,
    };
    assert_eq!(
        unsafe { sc_media_recovery_new_v1(&long_config.known, &mut handle) },
        SC_OK
    );
    let long_event = OversizedEvent {
        known: ScMediaRecoveryEventV1 {
            struct_size: size_of::<OversizedEvent>() as u32,
            ..event(SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED, 11)
        },
        future: 0x8877_6655_4433_2211,
    };
    let effects = apply(handle, &long_event.known);
    assert_eq!(effects.len(), 3);
    assert_eq!(long_event.future, 0x8877_6655_4433_2211);

    let mut wrong_event = event(SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED, 11);
    wrong_event.api_version = 99;
    let mut effect_slots = [blank_effect(); SC_MEDIA_RECOVERY_MAX_EFFECTS as usize];
    let mut effect_count = 0;
    assert_eq!(
        unsafe {
            sc_media_recovery_apply_v1(
                handle,
                &wrong_event,
                effect_slots.as_mut_ptr(),
                SC_MEDIA_RECOVERY_MAX_EFFECTS,
                &mut effect_count,
            )
        },
        SC_UNSUPPORTED_VERSION
    );
    assert_eq!(
        unsafe {
            sc_media_recovery_apply_v1(
                handle,
                (&short as *const VersionPrefix).cast::<ScMediaRecoveryEventV1>(),
                effect_slots.as_mut_ptr(),
                SC_MEDIA_RECOVERY_MAX_EFFECTS,
                &mut effect_count,
            )
        },
        SC_INVALID_ARGUMENT
    );

    let mut long_snapshot = OversizedSnapshot {
        known: ScMediaRecoverySnapshotV1 {
            struct_size: size_of::<OversizedSnapshot>() as u32,
            ..snapshot_slot()
        },
        future: 0xa5a5_a5a5_a5a5_a5a5,
    };
    assert_eq!(
        unsafe { sc_media_recovery_snapshot_v1(handle, &mut long_snapshot.known) },
        SC_OK
    );
    assert_eq!(
        long_snapshot.known.struct_size,
        size_of::<OversizedSnapshot>() as u32
    );
    assert_eq!(long_snapshot.future, 0xa5a5_a5a5_a5a5_a5a5);

    let mut short_snapshot = VersionPrefix {
        struct_size: size_of::<VersionPrefix>() as u32,
        api_version: SC_API_VERSION_V1,
    };
    assert_eq!(
        unsafe {
            sc_media_recovery_snapshot_v1(
                handle,
                (&mut short_snapshot as *mut VersionPrefix).cast::<ScMediaRecoverySnapshotV1>(),
            )
        },
        SC_INVALID_ARGUMENT
    );
    let mut wrong_snapshot = snapshot_slot();
    wrong_snapshot.api_version = 99;
    assert_eq!(
        unsafe { sc_media_recovery_snapshot_v1(handle, &mut wrong_snapshot) },
        SC_UNSUPPORTED_VERSION
    );
    assert_eq!(unsafe { sc_media_recovery_free_v1(handle) }, SC_OK);
}

#[test]
fn null_alignment_wrapping_and_alias_rules_reject_before_access() {
    let valid_config = config(SC_MEDIA_RECOVERY_BARRIER_RECEIVER_ACCEPTANCE, 3);
    let mut handle = ptr::null_mut();
    assert_eq!(
        unsafe { sc_media_recovery_new_v1(ptr::null(), &mut handle) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_media_recovery_new_v1(&valid_config, ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_media_recovery_new_v1(ptr::without_provenance(usize::MAX - 7), &mut handle) },
        SC_INVALID_ARGUMENT
    );
    let mut config_storage = [0_u64; 7];
    let misaligned_config = unsafe {
        let pointer = config_storage
            .as_mut_ptr()
            .cast::<u8>()
            .add(1)
            .cast::<ScMediaRecoveryConfigV1>();
        pointer.write_unaligned(valid_config);
        pointer
    };
    assert_eq!(
        unsafe { sc_media_recovery_new_v1(misaligned_config, &mut handle) },
        SC_INVALID_ARGUMENT
    );
    let mut new_alias = [0_u64; 6];
    let aliased_config = new_alias.as_mut_ptr().cast::<ScMediaRecoveryConfigV1>();
    unsafe { aliased_config.write(valid_config) };
    assert_eq!(
        unsafe {
            sc_media_recovery_new_v1(
                aliased_config,
                new_alias.as_mut_ptr().cast::<*mut ScMediaRecoveryV1>(),
            )
        },
        SC_INVALID_ARGUMENT
    );

    let handle = new_handle(&valid_config);
    let loss = event(SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED, 11);
    let mut effects = [blank_effect(); SC_MEDIA_RECOVERY_MAX_EFFECTS as usize];
    let mut count = 0_u32;
    for status in [
        unsafe {
            sc_media_recovery_apply_v1(
                ptr::null_mut(),
                &loss,
                effects.as_mut_ptr(),
                SC_MEDIA_RECOVERY_MAX_EFFECTS,
                &mut count,
            )
        },
        unsafe {
            sc_media_recovery_apply_v1(
                handle,
                ptr::null(),
                effects.as_mut_ptr(),
                SC_MEDIA_RECOVERY_MAX_EFFECTS,
                &mut count,
            )
        },
        unsafe {
            sc_media_recovery_apply_v1(
                handle,
                &loss,
                ptr::null_mut(),
                SC_MEDIA_RECOVERY_MAX_EFFECTS,
                &mut count,
            )
        },
        unsafe {
            sc_media_recovery_apply_v1(
                handle,
                &loss,
                effects.as_mut_ptr(),
                SC_MEDIA_RECOVERY_MAX_EFFECTS,
                ptr::null_mut(),
            )
        },
        unsafe {
            sc_media_recovery_apply_v1(
                handle,
                ptr::without_provenance(usize::MAX - 7),
                effects.as_mut_ptr(),
                SC_MEDIA_RECOVERY_MAX_EFFECTS,
                &mut count,
            )
        },
    ] {
        assert_eq!(status, SC_INVALID_ARGUMENT);
    }

    let mut alias_storage = [0_u64; 7];
    let aliased_event = alias_storage.as_mut_ptr().cast::<ScMediaRecoveryEventV1>();
    unsafe { aliased_event.write(loss) };
    assert_eq!(
        unsafe {
            sc_media_recovery_apply_v1(
                handle,
                aliased_event,
                alias_storage.as_mut_ptr().cast::<ScMediaRecoveryEffectV1>(),
                SC_MEDIA_RECOVERY_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_media_recovery_apply_v1(
                handle,
                &loss,
                effects.as_mut_ptr(),
                SC_MEDIA_RECOVERY_MAX_EFFECTS,
                effects.as_mut_ptr().cast::<u32>(),
            )
        },
        SC_INVALID_ARGUMENT
    );
    let mut event_storage = [0_u64; 8];
    let misaligned_event = unsafe {
        let pointer = event_storage
            .as_mut_ptr()
            .cast::<u8>()
            .add(1)
            .cast::<ScMediaRecoveryEventV1>();
        pointer.write_unaligned(loss);
        pointer
    };
    assert_eq!(
        unsafe {
            sc_media_recovery_apply_v1(
                handle,
                misaligned_event,
                effects.as_mut_ptr(),
                SC_MEDIA_RECOVERY_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );
    let mut effect_storage = [0_u64; 22];
    let misaligned_effects = unsafe {
        effect_storage
            .as_mut_ptr()
            .cast::<u8>()
            .add(1)
            .cast::<ScMediaRecoveryEffectV1>()
    };
    assert_eq!(
        unsafe {
            sc_media_recovery_apply_v1(
                handle,
                &loss,
                misaligned_effects,
                SC_MEDIA_RECOVERY_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_media_recovery_snapshot_v1(ptr::null(), &mut snapshot_slot()) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_media_recovery_snapshot_v1(handle, ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_media_recovery_snapshot_v1(handle, ptr::without_provenance_mut(usize::MAX - 7))
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_media_recovery_snapshot_v1(handle, handle.cast::<ScMediaRecoverySnapshotV1>())
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(snapshot(handle).state, SC_MEDIA_RECOVERY_STATE_ACTIVE);
    let misaligned_handle = unsafe { handle.cast::<u8>().add(1).cast::<ScMediaRecoveryV1>() };
    assert_eq!(
        unsafe { sc_media_recovery_free_v1(misaligned_handle) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(unsafe { sc_media_recovery_free_v1(handle) }, SC_OK);
    assert_eq!(unsafe { sc_media_recovery_free_v1(ptr::null_mut()) }, SC_OK);
}
