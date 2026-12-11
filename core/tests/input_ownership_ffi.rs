use std::mem::{align_of, offset_of, size_of};
use std::ptr;

use superconnect_core::{
    sc_input_ownership_apply_v1, sc_input_ownership_free_v1, sc_input_ownership_new_v1,
    sc_input_ownership_snapshot_v1, ScInputOwnershipConfigV1, ScInputOwnershipEffectV1,
    ScInputOwnershipEventV1, ScInputOwnershipSnapshotV1, ScInputOwnershipV1, SC_API_VERSION_V1,
    SC_BUFFER_TOO_SMALL, SC_INPUT_OWNERSHIP_EFFECT_FATAL, SC_INPUT_OWNERSHIP_EFFECT_FORWARD_INPUT,
    SC_INPUT_OWNERSHIP_EFFECT_INSTALL_DRIVER, SC_INPUT_OWNERSHIP_EFFECT_OWNERSHIP_CHANGED,
    SC_INPUT_OWNERSHIP_EFFECT_RELEASE_DRIVER, SC_INPUT_OWNERSHIP_EFFECT_SEND_REMOTE_RESET,
    SC_INPUT_OWNERSHIP_EVENT_BEGIN, SC_INPUT_OWNERSHIP_EVENT_DRIVER_FAILED,
    SC_INPUT_OWNERSHIP_EVENT_DRIVER_READY, SC_INPUT_OWNERSHIP_EVENT_DRIVER_RELEASED,
    SC_INPUT_OWNERSHIP_EVENT_ESCAPE_GESTURE, SC_INPUT_OWNERSHIP_EVENT_INPUT,
    SC_INPUT_OWNERSHIP_EVENT_RESET_SEND_SETTLED, SC_INPUT_OWNERSHIP_FATAL_DRIVER_FAILED,
    SC_INPUT_OWNERSHIP_KIND_POINTER, SC_INPUT_OWNERSHIP_MAX_EFFECTS, SC_INPUT_OWNERSHIP_RESET_SENT,
    SC_INPUT_OWNERSHIP_STATE_ARMING, SC_INPUT_OWNERSHIP_STATE_LOCAL,
    SC_INPUT_OWNERSHIP_STATE_RELEASING, SC_INPUT_OWNERSHIP_STATE_REMOTE, SC_INVALID_ARGUMENT,
    SC_OK, SC_UNSUPPORTED_VERSION,
};

fn config(first_action_id: u64) -> ScInputOwnershipConfigV1 {
    ScInputOwnershipConfigV1 {
        struct_size: size_of::<ScInputOwnershipConfigV1>() as u32,
        api_version: SC_API_VERSION_V1,
        first_action_id,
        reserved: 0,
    }
}

fn event(event_type: u32, generation: u64) -> ScInputOwnershipEventV1 {
    ScInputOwnershipEventV1 {
        struct_size: size_of::<ScInputOwnershipEventV1>() as u32,
        api_version: SC_API_VERSION_V1,
        event_type,
        value: 0,
        generation,
        sequence: 0,
        driver_operation_id: 0,
        remote_reset_id: 0,
        reserved: 0,
    }
}

fn blank_effect() -> ScInputOwnershipEffectV1 {
    ScInputOwnershipEffectV1 {
        struct_size: 0,
        api_version: 0,
        effect_type: 0,
        value: 0,
        generation: 0,
        sequence: 0,
        driver_operation_id: 0,
        remote_reset_id: 0,
        reserved: 0,
    }
}

fn snapshot_slot() -> ScInputOwnershipSnapshotV1 {
    ScInputOwnershipSnapshotV1 {
        struct_size: size_of::<ScInputOwnershipSnapshotV1>() as u32,
        api_version: SC_API_VERSION_V1,
        state: u32::MAX,
        reserved: 0,
        active_generation: u64::MAX,
    }
}

fn new_handle(first_action_id: u64) -> *mut ScInputOwnershipV1 {
    let mut handle = ptr::null_mut();
    assert_eq!(
        unsafe { sc_input_ownership_new_v1(&config(first_action_id), &mut handle) },
        SC_OK
    );
    assert!(!handle.is_null());
    handle
}

fn apply(
    handle: *mut ScInputOwnershipV1,
    input: &ScInputOwnershipEventV1,
) -> Vec<ScInputOwnershipEffectV1> {
    let mut output = [blank_effect(); SC_INPUT_OWNERSHIP_MAX_EFFECTS as usize];
    let mut count = u32::MAX;
    assert_eq!(
        unsafe {
            sc_input_ownership_apply_v1(
                handle,
                input,
                output.as_mut_ptr(),
                SC_INPUT_OWNERSHIP_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_OK
    );
    output[..count as usize].to_vec()
}

fn snapshot(handle: *const ScInputOwnershipV1) -> ScInputOwnershipSnapshotV1 {
    let mut output = snapshot_slot();
    assert_eq!(
        unsafe { sc_input_ownership_snapshot_v1(handle, &mut output) },
        SC_OK
    );
    output
}

#[test]
fn input_ownership_ffi_layout_is_fixed_width() {
    assert_eq!(size_of::<ScInputOwnershipConfigV1>(), 24);
    assert_eq!(size_of::<ScInputOwnershipEventV1>(), 56);
    assert_eq!(size_of::<ScInputOwnershipEffectV1>(), 56);
    assert_eq!(size_of::<ScInputOwnershipSnapshotV1>(), 24);
    let expected_alignment = if cfg!(all(target_pointer_width = "32", not(target_env = "msvc"))) {
        4
    } else {
        8
    };
    assert_eq!(align_of::<ScInputOwnershipConfigV1>(), expected_alignment);
    assert_eq!(align_of::<ScInputOwnershipEventV1>(), expected_alignment);
    assert_eq!(align_of::<ScInputOwnershipEffectV1>(), expected_alignment);
    assert_eq!(align_of::<ScInputOwnershipSnapshotV1>(), expected_alignment);
    assert_eq!(offset_of!(ScInputOwnershipConfigV1, first_action_id), 8);
    assert_eq!(offset_of!(ScInputOwnershipEventV1, generation), 16);
    assert_eq!(offset_of!(ScInputOwnershipEventV1, sequence), 24);
    assert_eq!(
        offset_of!(ScInputOwnershipEffectV1, driver_operation_id),
        32
    );
    assert_eq!(
        offset_of!(ScInputOwnershipSnapshotV1, active_generation),
        16
    );
}

#[test]
fn pull_abi_projects_semantic_input_and_escape_without_platform_keycodes() {
    let handle = new_handle(10);
    assert_eq!(snapshot(handle).state, SC_INPUT_OWNERSHIP_STATE_LOCAL);

    let begun = apply(handle, &event(SC_INPUT_OWNERSHIP_EVENT_BEGIN, 7));
    assert_eq!(begun.len(), 2);
    assert_eq!(begun[0].struct_size, 56);
    assert_eq!(begun[0].api_version, SC_API_VERSION_V1);
    assert_eq!(begun[0].reserved, 0);
    assert_eq!(
        begun[0].effect_type,
        SC_INPUT_OWNERSHIP_EFFECT_INSTALL_DRIVER
    );
    assert_eq!((begun[0].generation, begun[0].driver_operation_id), (7, 10));
    assert_eq!(
        begun[1].effect_type,
        SC_INPUT_OWNERSHIP_EFFECT_OWNERSHIP_CHANGED
    );
    assert_eq!(begun[1].value, SC_INPUT_OWNERSHIP_STATE_ARMING);

    let mut ready = event(SC_INPUT_OWNERSHIP_EVENT_DRIVER_READY, 7);
    ready.driver_operation_id = 10;
    let ready_effects = apply(handle, &ready);
    assert_eq!(ready_effects.len(), 1);
    assert_eq!(
        ready_effects[0].effect_type,
        SC_INPUT_OWNERSHIP_EFFECT_OWNERSHIP_CHANGED
    );
    assert_eq!(ready_effects[0].value, SC_INPUT_OWNERSHIP_STATE_REMOTE);

    let mut pointer = event(SC_INPUT_OWNERSHIP_EVENT_INPUT, 7);
    pointer.value = SC_INPUT_OWNERSHIP_KIND_POINTER;
    pointer.sequence = 1;
    let forwarded = apply(handle, &pointer);
    assert_eq!(forwarded.len(), 1);
    assert_eq!(
        forwarded[0].effect_type,
        SC_INPUT_OWNERSHIP_EFFECT_FORWARD_INPUT
    );
    assert_eq!(forwarded[0].value, SC_INPUT_OWNERSHIP_KIND_POINTER);
    assert_eq!((forwarded[0].generation, forwarded[0].sequence), (7, 1));

    let release = apply(handle, &event(SC_INPUT_OWNERSHIP_EVENT_ESCAPE_GESTURE, 7));
    assert_eq!(release.len(), 3);
    assert_eq!(
        release[0].effect_type,
        SC_INPUT_OWNERSHIP_EFFECT_SEND_REMOTE_RESET
    );
    assert_eq!(release[0].remote_reset_id, 11);
    assert_eq!(
        release[1].effect_type,
        SC_INPUT_OWNERSHIP_EFFECT_RELEASE_DRIVER
    );
    assert_eq!(release[1].driver_operation_id, 10);
    assert_eq!(
        release[2].effect_type,
        SC_INPUT_OWNERSHIP_EFFECT_OWNERSHIP_CHANGED
    );
    assert_eq!(release[2].value, SC_INPUT_OWNERSHIP_STATE_RELEASING);

    let mut settled = event(SC_INPUT_OWNERSHIP_EVENT_RESET_SEND_SETTLED, 7);
    settled.value = SC_INPUT_OWNERSHIP_RESET_SENT;
    settled.remote_reset_id = 11;
    assert!(apply(handle, &settled).is_empty());
    let mut released = event(SC_INPUT_OWNERSHIP_EVENT_DRIVER_RELEASED, 7);
    released.driver_operation_id = 10;
    let local = apply(handle, &released);
    assert_eq!(local.len(), 1);
    assert_eq!(
        local[0].effect_type,
        SC_INPUT_OWNERSHIP_EFFECT_OWNERSHIP_CHANGED
    );
    assert_eq!(local[0].value, SC_INPUT_OWNERSHIP_STATE_LOCAL);
    assert_eq!(snapshot(handle).active_generation, 0);
    assert_eq!(unsafe { sc_input_ownership_free_v1(handle) }, SC_OK);
}

#[test]
fn driver_failure_projects_the_bounded_four_effect_cleanup() {
    let handle = new_handle(20);
    apply(handle, &event(SC_INPUT_OWNERSHIP_EVENT_BEGIN, 9));
    let mut ready = event(SC_INPUT_OWNERSHIP_EVENT_DRIVER_READY, 9);
    ready.driver_operation_id = 20;
    apply(handle, &ready);

    let mut failed = event(SC_INPUT_OWNERSHIP_EVENT_DRIVER_FAILED, 9);
    failed.driver_operation_id = 20;
    let effects = apply(handle, &failed);
    assert_eq!(effects.len(), 4);
    assert_eq!(
        effects[0].effect_type,
        SC_INPUT_OWNERSHIP_EFFECT_SEND_REMOTE_RESET
    );
    assert_eq!(effects[0].remote_reset_id, 21);
    assert_eq!(
        effects[1].effect_type,
        SC_INPUT_OWNERSHIP_EFFECT_RELEASE_DRIVER
    );
    assert_eq!(effects[1].driver_operation_id, 20);
    assert_eq!(
        effects[2].effect_type,
        SC_INPUT_OWNERSHIP_EFFECT_OWNERSHIP_CHANGED
    );
    assert_eq!(effects[2].value, SC_INPUT_OWNERSHIP_STATE_RELEASING);
    assert_eq!(effects[3].effect_type, SC_INPUT_OWNERSHIP_EFFECT_FATAL);
    assert_eq!(effects[3].value, SC_INPUT_OWNERSHIP_FATAL_DRIVER_FAILED);
    assert_eq!(effects[3].generation, 9);
    assert_eq!(unsafe { sc_input_ownership_free_v1(handle) }, SC_OK);
}

#[test]
fn short_effect_capacity_reports_four_and_does_not_advance() {
    let handle = new_handle(1);
    let mut count = u32::MAX;
    assert_eq!(
        unsafe {
            sc_input_ownership_apply_v1(
                handle,
                &event(SC_INPUT_OWNERSHIP_EVENT_BEGIN, 1),
                ptr::null_mut(),
                SC_INPUT_OWNERSHIP_MAX_EFFECTS - 1,
                &mut count,
            )
        },
        SC_BUFFER_TOO_SMALL
    );
    assert_eq!(count, SC_INPUT_OWNERSHIP_MAX_EFFECTS);
    assert_eq!(snapshot(handle).state, SC_INPUT_OWNERSHIP_STATE_LOCAL);
    let effects = apply(handle, &event(SC_INPUT_OWNERSHIP_EVENT_BEGIN, 1));
    assert_eq!(effects[0].driver_operation_id, 1);
    assert_eq!(unsafe { sc_input_ownership_free_v1(handle) }, SC_OK);
}

#[test]
fn zero_identifiers_invalid_enums_irrelevant_fields_and_reserved_fail_closed() {
    let handle = new_handle(1);
    let invalid = [
        event(SC_INPUT_OWNERSHIP_EVENT_BEGIN, 0),
        event(0, 1),
        event(10, 1),
        {
            let mut value = event(SC_INPUT_OWNERSHIP_EVENT_INPUT, 1);
            value.value = SC_INPUT_OWNERSHIP_KIND_POINTER;
            value
        },
        {
            let mut value = event(SC_INPUT_OWNERSHIP_EVENT_INPUT, 1);
            value.value = 3;
            value.sequence = 1;
            value
        },
        event(SC_INPUT_OWNERSHIP_EVENT_DRIVER_READY, 1),
        event(SC_INPUT_OWNERSHIP_EVENT_DRIVER_RELEASED, 1),
        event(SC_INPUT_OWNERSHIP_EVENT_RESET_SEND_SETTLED, 1),
        {
            let mut value = event(SC_INPUT_OWNERSHIP_EVENT_RESET_SEND_SETTLED, 1);
            value.value = 3;
            value.remote_reset_id = 2;
            value
        },
        {
            let mut value = event(SC_INPUT_OWNERSHIP_EVENT_BEGIN, 1);
            value.sequence = 1;
            value
        },
        {
            let mut value = event(SC_INPUT_OWNERSHIP_EVENT_BEGIN, 1);
            value.reserved = 1;
            value
        },
    ];
    let mut output = [blank_effect(); SC_INPUT_OWNERSHIP_MAX_EFFECTS as usize];
    for input in invalid {
        let mut count = u32::MAX;
        assert_eq!(
            unsafe {
                sc_input_ownership_apply_v1(
                    handle,
                    &input,
                    output.as_mut_ptr(),
                    SC_INPUT_OWNERSHIP_MAX_EFFECTS,
                    &mut count,
                )
            },
            SC_INVALID_ARGUMENT
        );
        assert_eq!(count, 0);
        assert_eq!(snapshot(handle).state, SC_INPUT_OWNERSHIP_STATE_LOCAL);
    }
    assert_eq!(unsafe { sc_input_ownership_free_v1(handle) }, SC_OK);
}

#[repr(C, align(8))]
struct VersionPrefix {
    struct_size: u32,
    api_version: u32,
}

#[repr(C)]
struct OversizedConfig {
    known: ScInputOwnershipConfigV1,
    future: u64,
}

#[repr(C)]
struct OversizedEvent {
    known: ScInputOwnershipEventV1,
    future: u64,
}

#[repr(C)]
struct OversizedSnapshot {
    known: ScInputOwnershipSnapshotV1,
    future: u64,
}

#[test]
fn versioned_structs_reject_short_wrong_versions_and_accept_known_prefix_extensions() {
    let short = VersionPrefix {
        struct_size: size_of::<VersionPrefix>() as u32,
        api_version: SC_API_VERSION_V1,
    };
    let mut handle = ptr::null_mut();
    assert_eq!(
        unsafe {
            sc_input_ownership_new_v1(
                (&short as *const VersionPrefix).cast::<ScInputOwnershipConfigV1>(),
                &mut handle,
            )
        },
        SC_INVALID_ARGUMENT
    );
    let mut wrong = config(1);
    wrong.api_version = 99;
    assert_eq!(
        unsafe { sc_input_ownership_new_v1(&wrong, &mut handle) },
        SC_UNSUPPORTED_VERSION
    );

    let long_config = OversizedConfig {
        known: ScInputOwnershipConfigV1 {
            struct_size: size_of::<OversizedConfig>() as u32,
            ..config(5)
        },
        future: 0x1122_3344_5566_7788,
    };
    assert_eq!(
        unsafe { sc_input_ownership_new_v1(&long_config.known, &mut handle) },
        SC_OK
    );
    let long_event = OversizedEvent {
        known: ScInputOwnershipEventV1 {
            struct_size: size_of::<OversizedEvent>() as u32,
            ..event(SC_INPUT_OWNERSHIP_EVENT_BEGIN, 4)
        },
        future: 0x8877_6655_4433_2211,
    };
    let effects = apply(handle, &long_event.known);
    assert_eq!(effects[0].driver_operation_id, 5);
    assert_eq!(long_event.future, 0x8877_6655_4433_2211);

    let mut wrong_event = event(SC_INPUT_OWNERSHIP_EVENT_BEGIN, 5);
    wrong_event.api_version = 99;
    let mut effect_slots = [blank_effect(); SC_INPUT_OWNERSHIP_MAX_EFFECTS as usize];
    let mut effect_count = 0;
    assert_eq!(
        unsafe {
            sc_input_ownership_apply_v1(
                handle,
                &wrong_event,
                effect_slots.as_mut_ptr(),
                SC_INPUT_OWNERSHIP_MAX_EFFECTS,
                &mut effect_count,
            )
        },
        SC_UNSUPPORTED_VERSION
    );
    assert_eq!(
        unsafe {
            sc_input_ownership_apply_v1(
                handle,
                (&short as *const VersionPrefix).cast::<ScInputOwnershipEventV1>(),
                effect_slots.as_mut_ptr(),
                SC_INPUT_OWNERSHIP_MAX_EFFECTS,
                &mut effect_count,
            )
        },
        SC_INVALID_ARGUMENT
    );

    let mut long_snapshot = OversizedSnapshot {
        known: ScInputOwnershipSnapshotV1 {
            struct_size: size_of::<OversizedSnapshot>() as u32,
            ..snapshot_slot()
        },
        future: 0xa5a5_a5a5_a5a5_a5a5,
    };
    assert_eq!(
        unsafe { sc_input_ownership_snapshot_v1(handle, &mut long_snapshot.known) },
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
            sc_input_ownership_snapshot_v1(
                handle,
                (&mut short_snapshot as *mut VersionPrefix).cast::<ScInputOwnershipSnapshotV1>(),
            )
        },
        SC_INVALID_ARGUMENT
    );
    let mut wrong_snapshot = snapshot_slot();
    wrong_snapshot.api_version = 99;
    assert_eq!(
        unsafe { sc_input_ownership_snapshot_v1(handle, &mut wrong_snapshot) },
        SC_UNSUPPORTED_VERSION
    );
    assert_eq!(unsafe { sc_input_ownership_free_v1(handle) }, SC_OK);
}

#[test]
fn null_alignment_wrapping_and_alias_rules_reject_before_raw_access() {
    let mut handle = ptr::null_mut();
    assert_eq!(
        unsafe { sc_input_ownership_new_v1(ptr::null(), &mut handle) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_input_ownership_new_v1(&config(1), ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_input_ownership_new_v1(&config(0), &mut handle) },
        SC_INVALID_ARGUMENT
    );
    let invalid_config = ScInputOwnershipConfigV1 {
        reserved: 1,
        ..config(1)
    };
    assert_eq!(
        unsafe { sc_input_ownership_new_v1(&invalid_config, &mut handle) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_input_ownership_new_v1(ptr::without_provenance(usize::MAX - 7), &mut handle,) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_input_ownership_snapshot_v1(ptr::null(), &mut snapshot_slot()) },
        SC_INVALID_ARGUMENT
    );
    let mut misaligned_storage = [0_u64; 4];
    let misaligned_config = unsafe {
        let pointer = misaligned_storage
            .as_mut_ptr()
            .cast::<u8>()
            .add(1)
            .cast::<ScInputOwnershipConfigV1>();
        pointer.write_unaligned(config(1));
        pointer
    };
    assert_eq!(
        unsafe { sc_input_ownership_new_v1(misaligned_config, &mut handle) },
        SC_INVALID_ARGUMENT
    );
    let mut new_alias = [0_u64; 3];
    let aliased_config = new_alias.as_mut_ptr().cast::<ScInputOwnershipConfigV1>();
    unsafe { aliased_config.write(config(1)) };
    assert_eq!(
        unsafe {
            sc_input_ownership_new_v1(
                aliased_config,
                new_alias.as_mut_ptr().cast::<*mut ScInputOwnershipV1>(),
            )
        },
        SC_INVALID_ARGUMENT
    );

    let handle = new_handle(1);
    assert_eq!(
        unsafe { sc_input_ownership_snapshot_v1(handle, ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_input_ownership_snapshot_v1(handle, ptr::without_provenance_mut(usize::MAX - 7))
        },
        SC_INVALID_ARGUMENT
    );
    let begin = event(SC_INPUT_OWNERSHIP_EVENT_BEGIN, 1);
    let mut effects = [blank_effect(); SC_INPUT_OWNERSHIP_MAX_EFFECTS as usize];
    let mut count = 0_u32;
    assert_eq!(
        unsafe {
            sc_input_ownership_apply_v1(
                ptr::null_mut(),
                &begin,
                effects.as_mut_ptr(),
                SC_INPUT_OWNERSHIP_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_input_ownership_apply_v1(
                handle,
                ptr::null(),
                effects.as_mut_ptr(),
                SC_INPUT_OWNERSHIP_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_input_ownership_apply_v1(
                handle,
                &begin,
                ptr::null_mut(),
                SC_INPUT_OWNERSHIP_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_input_ownership_apply_v1(
                handle,
                &begin,
                effects.as_mut_ptr(),
                SC_INPUT_OWNERSHIP_MAX_EFFECTS,
                ptr::null_mut(),
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_input_ownership_apply_v1(
                handle,
                ptr::without_provenance(usize::MAX - 7),
                effects.as_mut_ptr(),
                SC_INPUT_OWNERSHIP_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );

    let mut alias_storage = [0_u64; 7];
    let aliased_event = alias_storage.as_mut_ptr().cast::<ScInputOwnershipEventV1>();
    unsafe { aliased_event.write(begin) };
    assert_eq!(
        unsafe {
            sc_input_ownership_apply_v1(
                handle,
                aliased_event,
                alias_storage
                    .as_mut_ptr()
                    .cast::<ScInputOwnershipEffectV1>(),
                SC_INPUT_OWNERSHIP_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_input_ownership_apply_v1(
                handle,
                &begin,
                effects.as_mut_ptr(),
                SC_INPUT_OWNERSHIP_MAX_EFFECTS,
                effects.as_mut_ptr().cast::<u32>(),
            )
        },
        SC_INVALID_ARGUMENT
    );

    let mut misaligned_event_storage = [0_u64; 8];
    let misaligned_event = unsafe {
        let pointer = misaligned_event_storage
            .as_mut_ptr()
            .cast::<u8>()
            .add(1)
            .cast::<ScInputOwnershipEventV1>();
        pointer.write_unaligned(begin);
        pointer
    };
    assert_eq!(
        unsafe {
            sc_input_ownership_apply_v1(
                handle,
                misaligned_event,
                effects.as_mut_ptr(),
                SC_INPUT_OWNERSHIP_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );
    let mut misaligned_effect_storage = [0_u64; 30];
    let misaligned_effects = unsafe {
        misaligned_effect_storage
            .as_mut_ptr()
            .cast::<u8>()
            .add(1)
            .cast::<ScInputOwnershipEffectV1>()
    };
    assert_eq!(
        unsafe {
            sc_input_ownership_apply_v1(
                handle,
                &begin,
                misaligned_effects,
                SC_INPUT_OWNERSHIP_MAX_EFFECTS,
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_input_ownership_snapshot_v1(handle, handle.cast::<ScInputOwnershipSnapshotV1>())
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(snapshot(handle).state, SC_INPUT_OWNERSHIP_STATE_LOCAL);
    let misaligned_handle = unsafe { handle.cast::<u8>().add(1).cast::<ScInputOwnershipV1>() };
    assert_eq!(
        unsafe { sc_input_ownership_free_v1(misaligned_handle) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(unsafe { sc_input_ownership_free_v1(handle) }, SC_OK);
    assert_eq!(
        unsafe { sc_input_ownership_free_v1(ptr::null_mut()) },
        SC_OK
    );
}
