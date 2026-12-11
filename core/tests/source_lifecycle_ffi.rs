use std::mem::{align_of, offset_of, size_of};
use std::ptr;

use superconnect_core::*;

fn config(first_generation: u64) -> ScSourceLifecycleConfigV1 {
    ScSourceLifecycleConfigV1 {
        struct_size: size_of::<ScSourceLifecycleConfigV1>() as u32,
        api_version: SC_API_VERSION_V1,
        first_generation,
        reserved: 0,
    }
}

fn event(event_type: u32, generation: u64) -> ScSourceLifecycleEventV1 {
    ScSourceLifecycleEventV1 {
        struct_size: size_of::<ScSourceLifecycleEventV1>() as u32,
        api_version: SC_API_VERSION_V1,
        event_type,
        reserved0: 0,
        generation,
        reserved: 0,
    }
}

fn effect_slot() -> ScSourceLifecycleEffectV1 {
    ScSourceLifecycleEffectV1 {
        struct_size: 0,
        api_version: 0,
        effect_type: 0,
        rejection: 0,
        generation: 0,
        reserved: 0,
    }
}

fn snapshot_slot() -> ScSourceLifecycleSnapshotV1 {
    ScSourceLifecycleSnapshotV1 {
        struct_size: size_of::<ScSourceLifecycleSnapshotV1>() as u32,
        api_version: SC_API_VERSION_V1,
        phase: 0,
        reserved0: 0,
        active_generation: 0,
        last_generation: 0,
        reserved: 0,
    }
}

fn new_handle(first_generation: u64) -> *mut ScSourceLifecycleV1 {
    let mut handle = ptr::null_mut();
    assert_eq!(
        unsafe { sc_source_lifecycle_new_v1(&config(first_generation), &mut handle) },
        SC_OK
    );
    assert!(!handle.is_null());
    handle
}

fn apply(
    handle: *mut ScSourceLifecycleV1,
    event: &ScSourceLifecycleEventV1,
) -> Vec<ScSourceLifecycleEffectV1> {
    let mut effects = [effect_slot(); SC_SOURCE_LIFECYCLE_MAX_EFFECTS as usize];
    let mut count = 0;
    assert_eq!(
        unsafe {
            sc_source_lifecycle_apply_v1(
                handle,
                event,
                effects.as_mut_ptr(),
                SC_SOURCE_LIFECYCLE_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_OK
    );
    effects[..count as usize].to_vec()
}

fn snapshot(handle: *mut ScSourceLifecycleV1) -> ScSourceLifecycleSnapshotV1 {
    let mut output = snapshot_slot();
    assert_eq!(
        unsafe { sc_source_lifecycle_snapshot_v1(handle, &mut output) },
        SC_OK
    );
    output
}

fn accepts(handle: *mut ScSourceLifecycleV1, generation: u64) -> u32 {
    let mut accepted = 2;
    assert_eq!(
        unsafe { sc_source_lifecycle_accepts_callback_v1(handle, generation, &mut accepted) },
        SC_OK
    );
    accepted
}

#[test]
fn source_lifecycle_ffi_layout_and_numeric_contract_are_fixed_width() {
    assert_eq!(size_of::<ScSourceLifecycleConfigV1>(), 24);
    assert_eq!(size_of::<ScSourceLifecycleEventV1>(), 32);
    assert_eq!(size_of::<ScSourceLifecycleEffectV1>(), 32);
    assert_eq!(size_of::<ScSourceLifecycleSnapshotV1>(), 40);
    assert_eq!(align_of::<ScSourceLifecycleConfigV1>(), 8);
    assert_eq!(align_of::<ScSourceLifecycleEventV1>(), 8);
    assert_eq!(align_of::<ScSourceLifecycleEffectV1>(), 8);
    assert_eq!(align_of::<ScSourceLifecycleSnapshotV1>(), 8);
    assert_eq!(offset_of!(ScSourceLifecycleConfigV1, first_generation), 8);
    assert_eq!(offset_of!(ScSourceLifecycleEventV1, generation), 16);
    assert_eq!(offset_of!(ScSourceLifecycleEffectV1, generation), 16);
    assert_eq!(
        offset_of!(ScSourceLifecycleSnapshotV1, active_generation),
        16
    );
    assert_eq!(SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED, 1);
    assert_eq!(SC_SOURCE_LIFECYCLE_EFFECT_REJECTED, 4);
    assert_eq!(SC_SOURCE_LIFECYCLE_PHASE_STOPPED, 4);
}

#[test]
fn pull_abi_drives_generation_scoped_start_stop_and_callback_acceptance() {
    let handle = new_handle(7);
    let started = apply(handle, &event(SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED, 0));
    assert_eq!(
        started[0].effect_type,
        SC_SOURCE_LIFECYCLE_EFFECT_START_DRIVERS
    );
    assert_eq!(started[0].generation, 7);
    assert_eq!(accepts(handle, 7), 1);
    assert_eq!(accepts(handle, 6), 0);

    let stopping = apply(handle, &event(SC_SOURCE_LIFECYCLE_EVENT_STOP_REQUESTED, 0));
    assert_eq!(
        stopping[0].effect_type,
        SC_SOURCE_LIFECYCLE_EFFECT_STOP_DRIVERS
    );
    assert_eq!(stopping[0].generation, 7);
    assert_eq!(accepts(handle, 7), 0);
    assert!(apply(handle, &event(SC_SOURCE_LIFECYCLE_EVENT_STOP_DRAINED, 6)).is_empty());
    assert_eq!(snapshot(handle).phase, SC_SOURCE_LIFECYCLE_PHASE_STOPPING);

    let stopped = apply(handle, &event(SC_SOURCE_LIFECYCLE_EVENT_STOP_DRAINED, 7));
    assert_eq!(stopped[0].effect_type, SC_SOURCE_LIFECYCLE_EFFECT_STOPPED);
    assert_eq!(stopped[0].generation, 7);
    let restarted = apply(handle, &event(SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED, 0));
    assert_eq!(restarted[0].generation, 8);
    assert_eq!(accepts(handle, 7), 0);
    assert_eq!(accepts(handle, 8), 1);
    assert_eq!(unsafe { sc_source_lifecycle_free_v1(handle) }, SC_OK);
}

#[test]
fn duplicate_start_is_typed_and_short_capacity_never_advances() {
    let handle = new_handle(1);
    let before = snapshot(handle);
    let mut count = 77;
    assert_eq!(
        unsafe {
            sc_source_lifecycle_apply_v1(
                handle,
                &event(SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED, 0),
                ptr::null_mut(),
                0,
                &mut count,
            )
        },
        SC_BUFFER_TOO_SMALL
    );
    assert_eq!(count, SC_SOURCE_LIFECYCLE_MAX_EFFECTS);
    assert_eq!(snapshot(handle), before);

    apply(handle, &event(SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED, 0));
    let running = snapshot(handle);
    let rejected = apply(handle, &event(SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED, 0));
    assert_eq!(rejected[0].effect_type, SC_SOURCE_LIFECYCLE_EFFECT_REJECTED);
    assert_eq!(
        rejected[0].rejection,
        SC_SOURCE_LIFECYCLE_REJECTION_ALREADY_RUNNING
    );
    assert_eq!(rejected[0].generation, 1);
    assert_eq!(snapshot(handle), running);

    apply(handle, &event(SC_SOURCE_LIFECYCLE_EVENT_STOP_REQUESTED, 0));
    assert!(apply(handle, &event(SC_SOURCE_LIFECYCLE_EVENT_STOP_REQUESTED, 0)).is_empty());
    assert_eq!(unsafe { sc_source_lifecycle_free_v1(handle) }, SC_OK);
}

#[test]
fn generation_exhaustion_is_a_typed_non_advancing_ffi_effect() {
    let handle = new_handle(u64::MAX);
    apply(handle, &event(SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED, 0));
    apply(handle, &event(SC_SOURCE_LIFECYCLE_EVENT_STOP_REQUESTED, 0));
    apply(
        handle,
        &event(SC_SOURCE_LIFECYCLE_EVENT_STOP_DRAINED, u64::MAX),
    );
    let before = snapshot(handle);
    let rejected = apply(handle, &event(SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED, 0));
    assert_eq!(
        rejected[0].rejection,
        SC_SOURCE_LIFECYCLE_REJECTION_GENERATION_EXHAUSTED
    );
    assert_eq!(rejected[0].generation, 0);
    assert_eq!(snapshot(handle), before);
    assert_eq!(unsafe { sc_source_lifecycle_free_v1(handle) }, SC_OK);
}

#[repr(C)]
struct ExtendedConfig {
    prefix: ScSourceLifecycleConfigV1,
    future: u64,
}

#[repr(C)]
struct ExtendedSnapshot {
    prefix: ScSourceLifecycleSnapshotV1,
    future: u64,
}

#[test]
fn versioned_prefixes_accept_extensions_and_preserve_future_output() {
    let mut extended_config = ExtendedConfig {
        prefix: config(3),
        future: 0xa5a5_a5a5_a5a5_a5a5,
    };
    extended_config.prefix.struct_size = size_of::<ExtendedConfig>() as u32;
    let mut handle = ptr::null_mut();
    assert_eq!(
        unsafe { sc_source_lifecycle_new_v1(&extended_config.prefix, &mut handle) },
        SC_OK
    );

    let mut extended_snapshot = ExtendedSnapshot {
        prefix: snapshot_slot(),
        future: 0x5a5a_5a5a_5a5a_5a5a,
    };
    extended_snapshot.prefix.struct_size = size_of::<ExtendedSnapshot>() as u32;
    assert_eq!(
        unsafe { sc_source_lifecycle_snapshot_v1(handle, &mut extended_snapshot.prefix) },
        SC_OK
    );
    assert_eq!(
        extended_snapshot.prefix.phase,
        SC_SOURCE_LIFECYCLE_PHASE_IDLE
    );
    assert_eq!(
        extended_snapshot.prefix.struct_size as usize,
        size_of::<ExtendedSnapshot>()
    );
    assert_eq!(extended_snapshot.future, 0x5a5a_5a5a_5a5a_5a5a);
    assert_eq!(unsafe { sc_source_lifecycle_free_v1(handle) }, SC_OK);
}

#[test]
fn invalid_records_versions_and_pointer_aliases_fail_before_state_changes() {
    for mutate in [
        |value: &mut ScSourceLifecycleConfigV1| value.first_generation = 0,
        |value: &mut ScSourceLifecycleConfigV1| value.reserved = 1,
    ] {
        let mut value = config(1);
        mutate(&mut value);
        let mut handle = ptr::dangling_mut::<ScSourceLifecycleV1>();
        assert_eq!(
            unsafe { sc_source_lifecycle_new_v1(&value, &mut handle) },
            SC_INVALID_ARGUMENT
        );
        assert!(handle.is_null());
    }

    let handle = new_handle(1);
    let before = snapshot(handle);
    let mut effects = [effect_slot(); SC_SOURCE_LIFECYCLE_MAX_EFFECTS as usize];
    let mut count = 0;
    let mut invalid = event(SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED, 9);
    assert_eq!(
        unsafe {
            sc_source_lifecycle_apply_v1(
                handle,
                &invalid,
                effects.as_mut_ptr(),
                SC_SOURCE_LIFECYCLE_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );
    invalid.generation = 0;
    invalid.api_version += 1;
    assert_eq!(
        unsafe {
            sc_source_lifecycle_apply_v1(
                handle,
                &invalid,
                effects.as_mut_ptr(),
                SC_SOURCE_LIFECYCLE_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_UNSUPPORTED_VERSION
    );
    assert_eq!(
        unsafe {
            sc_source_lifecycle_apply_v1(
                handle,
                &event(SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED, 0),
                handle.cast::<ScSourceLifecycleEffectV1>(),
                SC_SOURCE_LIFECYCLE_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(snapshot(handle), before);
    assert_eq!(
        unsafe { sc_source_lifecycle_free_v1(ptr::null_mut()) },
        SC_OK
    );
    assert_eq!(unsafe { sc_source_lifecycle_free_v1(handle) }, SC_OK);
}
