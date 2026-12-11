use std::mem::{align_of, size_of};
use std::ptr;

use superconnect_core::{
    sc_admission_apply_v1, sc_admission_free_v1, sc_admission_new_v1, sc_admission_snapshot_v1,
    ScAdmissionConfigV1, ScAdmissionEffectV1, ScAdmissionEventV1, ScAdmissionSnapshotV1,
    ScAdmissionV1, SC_ADMISSION_EFFECT_ACTIVE_RELEASED, SC_ADMISSION_EFFECT_ARM_TIMER,
    SC_ADMISSION_EFFECT_CANCEL_TIMER, SC_ADMISSION_EFFECT_CLAIM, SC_ADMISSION_EFFECT_CLOSE,
    SC_ADMISSION_EFFECT_PENDING_RELEASED, SC_ADMISSION_EFFECT_REJECT_BUSY,
    SC_ADMISSION_EFFECT_REJECT_CAPACITY, SC_ADMISSION_EVENT_ACCEPTED,
    SC_ADMISSION_EVENT_AUTHENTICATED, SC_ADMISSION_EVENT_CLOSED, SC_ADMISSION_EVENT_PAIRING_PROMPT,
    SC_ADMISSION_EVENT_TIMED_OUT, SC_ADMISSION_TIMER_AUTHENTICATION, SC_ADMISSION_TIMER_NONE,
    SC_ADMISSION_TIMER_PAIRING, SC_API_VERSION_V1, SC_BUFFER_TOO_SMALL, SC_INVALID_ARGUMENT, SC_OK,
    SC_UNSUPPORTED_VERSION,
};

fn config(max_pending: u32) -> ScAdmissionConfigV1 {
    ScAdmissionConfigV1 {
        struct_size: size_of::<ScAdmissionConfigV1>() as u32,
        api_version: SC_API_VERSION_V1,
        max_pending,
        reserved: 0,
    }
}

fn event(kind: u32, owner: u64, token: u64) -> ScAdmissionEventV1 {
    ScAdmissionEventV1 {
        struct_size: size_of::<ScAdmissionEventV1>() as u32,
        api_version: SC_API_VERSION_V1,
        kind,
        reserved: 0,
        owner,
        token,
    }
}

fn blank_effect() -> ScAdmissionEffectV1 {
    ScAdmissionEffectV1 {
        struct_size: 0,
        api_version: 0,
        kind: 0,
        timer_kind: 0,
        owner: 0,
        token: 0,
        timeout_ms: 0,
    }
}

fn snapshot() -> ScAdmissionSnapshotV1 {
    ScAdmissionSnapshotV1 {
        struct_size: size_of::<ScAdmissionSnapshotV1>() as u32,
        api_version: SC_API_VERSION_V1,
        active_owner: u64::MAX,
        pending_count: u32::MAX,
        max_pending: u32::MAX,
        reserved: [u32::MAX; 2],
    }
}

fn admission(max_pending: u32) -> *mut ScAdmissionV1 {
    let mut handle = ptr::null_mut();
    assert_eq!(
        unsafe { sc_admission_new_v1(&config(max_pending), &mut handle) },
        SC_OK
    );
    assert!(!handle.is_null());
    handle
}

fn apply(
    handle: *mut ScAdmissionV1,
    input: &ScAdmissionEventV1,
    output: &mut [ScAdmissionEffectV1],
) -> (i32, usize, usize) {
    let mut written = usize::MAX;
    let mut needed = usize::MAX;
    let status = unsafe {
        sc_admission_apply_v1(
            handle,
            input,
            output.as_mut_ptr(),
            output.len(),
            size_of::<ScAdmissionEffectV1>(),
            &mut written,
            &mut needed,
        )
    };
    (status, written, needed)
}

#[test]
fn pull_capacity_is_exact_and_does_not_commit_on_short_output() {
    let handle = admission(2);
    let accepted = event(SC_ADMISSION_EVENT_ACCEPTED, 7, 0);
    let mut written = usize::MAX;
    let mut needed = usize::MAX;

    assert_eq!(
        unsafe {
            sc_admission_apply_v1(
                handle,
                &accepted,
                ptr::null_mut(),
                0,
                size_of::<ScAdmissionEffectV1>(),
                &mut written,
                &mut needed,
            )
        },
        SC_BUFFER_TOO_SMALL
    );
    assert_eq!((written, needed), (0, 1));

    let mut state = snapshot();
    assert_eq!(
        unsafe { sc_admission_snapshot_v1(handle, &mut state) },
        SC_OK
    );
    assert_eq!(
        (state.active_owner, state.pending_count, state.max_pending),
        (0, 0, 2)
    );

    let mut output = [blank_effect(); 2];
    assert_eq!(apply(handle, &accepted, &mut output[..1]), (SC_OK, 1, 1));
    assert_eq!(
        output[0],
        ScAdmissionEffectV1 {
            struct_size: 40,
            api_version: SC_API_VERSION_V1,
            kind: SC_ADMISSION_EFFECT_ARM_TIMER,
            timer_kind: SC_ADMISSION_TIMER_AUTHENTICATION,
            owner: 7,
            token: 1,
            timeout_ms: 10_000,
        }
    );

    let pairing = event(SC_ADMISSION_EVENT_PAIRING_PROMPT, 7, 0);
    output.fill(blank_effect());
    assert_eq!(
        apply(handle, &pairing, &mut output[..1]),
        (SC_BUFFER_TOO_SMALL, 0, 2)
    );
    assert_eq!(output[0], blank_effect());
    assert_eq!(apply(handle, &pairing, &mut output), (SC_OK, 2, 2));
    assert_eq!(
        output,
        [
            ScAdmissionEffectV1 {
                struct_size: 40,
                api_version: SC_API_VERSION_V1,
                kind: SC_ADMISSION_EFFECT_CANCEL_TIMER,
                timer_kind: SC_ADMISSION_TIMER_NONE,
                owner: 7,
                token: 1,
                timeout_ms: 0,
            },
            ScAdmissionEffectV1 {
                struct_size: 40,
                api_version: SC_API_VERSION_V1,
                kind: SC_ADMISSION_EFFECT_ARM_TIMER,
                timer_kind: SC_ADMISSION_TIMER_PAIRING,
                owner: 7,
                token: 2,
                timeout_ms: 75_000,
            },
        ]
    );

    assert_eq!(unsafe { sc_admission_free_v1(handle) }, SC_OK);
}

#[test]
fn effect_projection_and_snapshot_match_safe_admission_semantics() {
    let handle = admission(1);
    let mut output = [blank_effect(); 2];

    assert_eq!(
        apply(
            handle,
            &event(SC_ADMISSION_EVENT_ACCEPTED, 10, 0),
            &mut output
        ),
        (SC_OK, 1, 1)
    );
    assert_eq!(
        apply(
            handle,
            &event(SC_ADMISSION_EVENT_ACCEPTED, 11, 0),
            &mut output
        ),
        (SC_OK, 1, 1)
    );
    assert_eq!(output[0].kind, SC_ADMISSION_EFFECT_REJECT_CAPACITY);
    assert_eq!(output[0].owner, 11);

    assert_eq!(
        apply(
            handle,
            &event(SC_ADMISSION_EVENT_AUTHENTICATED, 10, 0),
            &mut output
        ),
        (SC_OK, 2, 2)
    );
    assert_eq!(output[0].kind, SC_ADMISSION_EFFECT_CANCEL_TIMER);
    assert_eq!(output[1].kind, SC_ADMISSION_EFFECT_CLAIM);

    assert_eq!(
        apply(
            handle,
            &event(SC_ADMISSION_EVENT_ACCEPTED, 12, 0),
            &mut output
        ),
        (SC_OK, 1, 1)
    );
    assert_eq!(output[0].kind, SC_ADMISSION_EFFECT_REJECT_BUSY);

    assert_eq!(
        apply(
            handle,
            &event(SC_ADMISSION_EVENT_CLOSED, 10, 0),
            &mut output
        ),
        (SC_OK, 1, 1)
    );
    assert_eq!(output[0].kind, SC_ADMISSION_EFFECT_ACTIVE_RELEASED);

    assert_eq!(
        apply(
            handle,
            &event(SC_ADMISSION_EVENT_ACCEPTED, 13, 0),
            &mut output
        ),
        (SC_OK, 1, 1)
    );
    let token = output[0].token;
    assert_eq!(
        apply(
            handle,
            &event(SC_ADMISSION_EVENT_TIMED_OUT, 13, token),
            &mut output
        ),
        (SC_OK, 2, 2)
    );
    assert_eq!(output[0].kind, SC_ADMISSION_EFFECT_CLOSE);
    assert_eq!(output[1].kind, SC_ADMISSION_EFFECT_PENDING_RELEASED);

    let mut state = snapshot();
    assert_eq!(
        unsafe { sc_admission_snapshot_v1(handle, &mut state) },
        SC_OK
    );
    assert_eq!(
        (state.active_owner, state.pending_count, state.max_pending),
        (0, 0, 1)
    );
    assert_eq!(unsafe { sc_admission_free_v1(handle) }, SC_OK);
}

#[test]
fn zero_owner_invalid_event_payloads_and_unknown_enums_fail_closed() {
    let handle = admission(2);
    let mut output = [blank_effect(); 2];
    let invalid = [
        event(SC_ADMISSION_EVENT_ACCEPTED, 0, 0),
        event(0, 1, 0),
        event(6, 1, 0),
        event(SC_ADMISSION_EVENT_ACCEPTED, 1, 9),
        event(SC_ADMISSION_EVENT_TIMED_OUT, 1, 0),
        ScAdmissionEventV1 {
            reserved: 1,
            ..event(SC_ADMISSION_EVENT_ACCEPTED, 1, 0)
        },
    ];
    for input in invalid {
        assert_eq!(
            apply(handle, &input, &mut output),
            (SC_INVALID_ARGUMENT, 0, 0)
        );
    }

    let mut state = snapshot();
    assert_eq!(
        unsafe { sc_admission_snapshot_v1(handle, &mut state) },
        SC_OK
    );
    assert_eq!((state.active_owner, state.pending_count), (0, 0));
    assert_eq!(unsafe { sc_admission_free_v1(handle) }, SC_OK);
}

#[repr(C)]
struct VersionPrefix {
    struct_size: u32,
    api_version: u32,
}

#[repr(C)]
struct OversizedConfig {
    known: ScAdmissionConfigV1,
    future: u64,
}

#[repr(C)]
struct OversizedEvent {
    known: ScAdmissionEventV1,
    future: u64,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct OversizedEffect {
    known: ScAdmissionEffectV1,
    future: u64,
}

#[repr(C)]
struct OversizedSnapshot {
    known: ScAdmissionSnapshotV1,
    future: u64,
}

#[test]
fn versioned_structs_accept_oversized_prefixes_and_preserve_future_bytes() {
    let long_config = OversizedConfig {
        known: ScAdmissionConfigV1 {
            struct_size: size_of::<OversizedConfig>() as u32,
            ..config(2)
        },
        future: 0x1122_3344_5566_7788,
    };
    let mut handle = ptr::null_mut();
    assert_eq!(
        unsafe { sc_admission_new_v1(&long_config.known, &mut handle) },
        SC_OK
    );
    assert_eq!(long_config.future, 0x1122_3344_5566_7788);

    let long_event = OversizedEvent {
        known: ScAdmissionEventV1 {
            struct_size: size_of::<OversizedEvent>() as u32,
            ..event(SC_ADMISSION_EVENT_ACCEPTED, 9, 0)
        },
        future: 0x8877_6655_4433_2211,
    };
    let mut output = [OversizedEffect {
        known: blank_effect(),
        future: 0xa5a5_a5a5_a5a5_a5a5,
    }];
    let mut written = 0;
    let mut needed = 0;
    assert_eq!(
        unsafe {
            sc_admission_apply_v1(
                handle,
                &long_event.known,
                output.as_mut_ptr().cast(),
                output.len(),
                size_of::<OversizedEffect>(),
                &mut written,
                &mut needed,
            )
        },
        SC_OK
    );
    assert_eq!((written, needed), (1, 1));
    assert_eq!(
        output[0].known.struct_size,
        size_of::<OversizedEffect>() as u32
    );
    assert_eq!(output[0].known.kind, SC_ADMISSION_EFFECT_ARM_TIMER);
    assert_eq!(output[0].future, 0xa5a5_a5a5_a5a5_a5a5);

    let mut pairing_output = [
        OversizedEffect {
            known: blank_effect(),
            future: 0x1111_1111_1111_1111,
        },
        OversizedEffect {
            known: blank_effect(),
            future: 0x2222_2222_2222_2222,
        },
    ];
    assert_eq!(
        unsafe {
            sc_admission_apply_v1(
                handle,
                &event(SC_ADMISSION_EVENT_PAIRING_PROMPT, 9, 0),
                pairing_output.as_mut_ptr().cast(),
                pairing_output.len(),
                size_of::<OversizedEffect>(),
                &mut written,
                &mut needed,
            )
        },
        SC_OK
    );
    assert_eq!((written, needed), (2, 2));
    assert_eq!(
        (pairing_output[0].known.kind, pairing_output[1].known.kind),
        (
            SC_ADMISSION_EFFECT_CANCEL_TIMER,
            SC_ADMISSION_EFFECT_ARM_TIMER
        )
    );
    assert_eq!(
        (pairing_output[0].future, pairing_output[1].future),
        (0x1111_1111_1111_1111, 0x2222_2222_2222_2222)
    );

    let mut long_snapshot = OversizedSnapshot {
        known: ScAdmissionSnapshotV1 {
            struct_size: size_of::<OversizedSnapshot>() as u32,
            ..snapshot()
        },
        future: 0x0102_0304_0506_0708,
    };
    assert_eq!(
        unsafe { sc_admission_snapshot_v1(handle, &mut long_snapshot.known) },
        SC_OK
    );
    assert_eq!(long_snapshot.known.pending_count, 1);
    assert_eq!(long_snapshot.future, 0x0102_0304_0506_0708);
    assert_eq!(unsafe { sc_admission_free_v1(handle) }, SC_OK);
}

#[test]
fn undersized_wrong_version_null_alignment_and_aliases_are_rejected() {
    let short = VersionPrefix {
        struct_size: size_of::<VersionPrefix>() as u32,
        api_version: SC_API_VERSION_V1,
    };
    let mut handle = ptr::null_mut();
    assert_eq!(
        unsafe {
            sc_admission_new_v1(
                (&short as *const VersionPrefix).cast::<ScAdmissionConfigV1>(),
                &mut handle,
            )
        },
        SC_INVALID_ARGUMENT
    );
    let mut wrong = config(1);
    wrong.api_version = 99;
    assert_eq!(
        unsafe { sc_admission_new_v1(&wrong, &mut handle) },
        SC_UNSUPPORTED_VERSION
    );
    assert_eq!(
        unsafe { sc_admission_new_v1(ptr::null(), &mut handle) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_admission_new_v1(&config(1), ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_admission_new_v1(&config(0), &mut handle) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_admission_new_v1(&config(65), &mut handle) },
        SC_INVALID_ARGUMENT
    );
    let reserved_config = ScAdmissionConfigV1 {
        reserved: 1,
        ..config(1)
    };
    assert_eq!(
        unsafe { sc_admission_new_v1(&reserved_config, &mut handle) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_admission_new_v1(ptr::without_provenance(usize::MAX - 7), &mut handle,) },
        SC_INVALID_ARGUMENT
    );
    let mut misaligned_config_storage = [0u64; 3];
    let misaligned_config = unsafe {
        let pointer = misaligned_config_storage
            .as_mut_ptr()
            .cast::<u8>()
            .add(1)
            .cast::<ScAdmissionConfigV1>();
        pointer.write_unaligned(config(1));
        pointer
    };
    assert_eq!(
        unsafe { sc_admission_new_v1(misaligned_config, &mut handle) },
        SC_INVALID_ARGUMENT
    );
    let mut aliased_new_storage = [0u64; 2];
    let aliased_config = aliased_new_storage
        .as_mut_ptr()
        .cast::<ScAdmissionConfigV1>();
    unsafe { aliased_config.write(config(1)) };
    assert_eq!(
        unsafe {
            sc_admission_new_v1(
                aliased_config,
                aliased_new_storage
                    .as_mut_ptr()
                    .cast::<*mut ScAdmissionV1>(),
            )
        },
        SC_INVALID_ARGUMENT
    );
    let handle = admission(2);
    let input = event(SC_ADMISSION_EVENT_ACCEPTED, 1, 0);
    let mut output = [blank_effect(); 2];
    let mut written = 0usize;
    let mut needed = 0usize;
    let written_pointer = &mut written as *mut usize;
    assert_eq!(
        unsafe {
            sc_admission_apply_v1(
                handle,
                ptr::without_provenance(usize::MAX - 7),
                ptr::null_mut(),
                0,
                size_of::<ScAdmissionEffectV1>(),
                &mut written,
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_admission_apply_v1(
                handle,
                &input,
                output.as_mut_ptr(),
                output.len(),
                size_of::<ScAdmissionEffectV1>(),
                written_pointer,
                written_pointer,
            )
        },
        SC_INVALID_ARGUMENT
    );

    let mut alias_storage = [0u64; 5];
    let aliased_event = alias_storage.as_mut_ptr().cast::<ScAdmissionEventV1>();
    unsafe { aliased_event.write(input) };
    assert_eq!(
        unsafe {
            sc_admission_apply_v1(
                handle,
                aliased_event,
                alias_storage.as_mut_ptr().cast::<ScAdmissionEffectV1>(),
                1,
                size_of::<ScAdmissionEffectV1>(),
                &mut written,
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
    let aliased_effects = alias_storage.as_mut_ptr().cast::<ScAdmissionEffectV1>();
    assert_eq!(
        unsafe {
            sc_admission_apply_v1(
                handle,
                &input,
                aliased_effects,
                1,
                size_of::<ScAdmissionEffectV1>(),
                alias_storage.as_mut_ptr().cast::<usize>(),
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_admission_apply_v1(
                handle,
                &input,
                ptr::null_mut(),
                1,
                size_of::<ScAdmissionEffectV1>(),
                &mut written,
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_admission_apply_v1(
                handle,
                &input,
                output.as_mut_ptr(),
                output.len(),
                size_of::<ScAdmissionEffectV1>() - 1,
                &mut written,
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_admission_apply_v1(
                handle,
                &input,
                output.as_mut_ptr(),
                usize::MAX,
                size_of::<ScAdmissionEffectV1>(),
                &mut written,
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );

    let mut bytes = [0u8; 128];
    let misaligned = unsafe { bytes.as_mut_ptr().add(1).cast::<ScAdmissionEffectV1>() };
    assert_ne!((misaligned as usize) % align_of::<ScAdmissionEffectV1>(), 0);
    assert_eq!(
        unsafe {
            sc_admission_apply_v1(
                handle,
                &input,
                misaligned,
                1,
                size_of::<ScAdmissionEffectV1>(),
                &mut written,
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );

    let mut short_event = VersionPrefix {
        struct_size: size_of::<VersionPrefix>() as u32,
        api_version: SC_API_VERSION_V1,
    };
    assert_eq!(
        unsafe {
            sc_admission_apply_v1(
                handle,
                (&mut short_event as *mut VersionPrefix).cast::<ScAdmissionEventV1>(),
                output.as_mut_ptr(),
                output.len(),
                size_of::<ScAdmissionEffectV1>(),
                &mut written,
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
    let mut misaligned_event_storage = [0u64; 5];
    let misaligned_event = unsafe {
        let pointer = misaligned_event_storage
            .as_mut_ptr()
            .cast::<u8>()
            .add(1)
            .cast::<ScAdmissionEventV1>();
        pointer.write_unaligned(input);
        pointer
    };
    assert_eq!(
        unsafe {
            sc_admission_apply_v1(
                handle,
                misaligned_event,
                output.as_mut_ptr(),
                output.len(),
                size_of::<ScAdmissionEffectV1>(),
                &mut written,
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
    let mut short_snapshot = VersionPrefix {
        struct_size: size_of::<VersionPrefix>() as u32,
        api_version: SC_API_VERSION_V1,
    };
    assert_eq!(
        unsafe {
            sc_admission_snapshot_v1(
                handle,
                (&mut short_snapshot as *mut VersionPrefix).cast::<ScAdmissionSnapshotV1>(),
            )
        },
        SC_INVALID_ARGUMENT
    );
    let mut wrong_snapshot = snapshot();
    wrong_snapshot.api_version = 99;
    assert_eq!(
        unsafe { sc_admission_snapshot_v1(handle, &mut wrong_snapshot) },
        SC_UNSUPPORTED_VERSION
    );
    assert_eq!(
        unsafe { sc_admission_snapshot_v1(handle, ptr::without_provenance_mut(usize::MAX - 7)) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_admission_snapshot_v1(handle, handle.cast::<ScAdmissionSnapshotV1>()) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(unsafe { sc_admission_free_v1(handle) }, SC_OK);
    assert_eq!(unsafe { sc_admission_free_v1(ptr::null_mut()) }, SC_OK);
}
