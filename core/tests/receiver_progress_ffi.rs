use std::mem::{align_of, offset_of, size_of};
use std::ptr;

use superconnect_core::*;

fn config() -> ScReceiverProgressConfigV1 {
    ScReceiverProgressConfigV1 {
        struct_size: size_of::<ScReceiverProgressConfigV1>() as u32,
        api_version: SC_API_VERSION_V1,
        max_tracked_frames: 8,
        reserved: 0,
        session_generation: 9,
        started_at_us: 100,
    }
}

fn event(event_type: u32) -> ScReceiverProgressEventV1 {
    ScReceiverProgressEventV1 {
        struct_size: size_of::<ScReceiverProgressEventV1>() as u32,
        api_version: SC_API_VERSION_V1,
        event_type,
        anchor: 0,
        fatal_reason: 0,
        reserved: 0,
        session_generation: 9,
        source_frame_id: 0,
        observed_at_us: 110,
        reserved_u64: 0,
    }
}

fn effect_slot() -> ScReceiverProgressEffectV1 {
    ScReceiverProgressEffectV1 {
        struct_size: size_of::<ScReceiverProgressEffectV1>() as u32,
        api_version: SC_API_VERSION_V1,
        effect_type: 0,
        stage: 0,
        phase: 0,
        previous_phase: 0,
        ignore_reason: 0,
        fatal_reason: 0,
        flags: 0,
        reserved: 0,
        session_generation: 0,
        source_frame_id: 0,
        flushed_frames: 0,
        reserved_u64: 0,
    }
}

fn snapshot_slot() -> ScReceiverProgressSnapshotV1 {
    ScReceiverProgressSnapshotV1 {
        struct_size: size_of::<ScReceiverProgressSnapshotV1>() as u32,
        api_version: SC_API_VERSION_V1,
        phase: 0,
        fatal_reason: 0,
        bottleneck_stage: 0,
        tracked_frames: 0,
        in_flight_frames: 0,
        reserved: 0,
        session_generation: 0,
        phase_since_us: 0,
        phase_age_us: 0,
        latest_event_at_us: 0,
        stage_counts: [0; SC_RECEIVER_PROGRESS_STAGE_COUNT as usize],
        latest_source_frame_ids: [0; SC_RECEIVER_PROGRESS_STAGE_COUNT as usize],
        latest_observed_at_us: [0; SC_RECEIVER_PROGRESS_STAGE_COUNT as usize],
        last_stage_latency_us: [0; SC_RECEIVER_PROGRESS_TRANSITION_COUNT as usize],
        max_stage_latency_us: [0; SC_RECEIVER_PROGRESS_TRANSITION_COUNT as usize],
        ignored_counts: [0; SC_RECEIVER_PROGRESS_IGNORE_REASON_COUNT as usize],
        bottleneck_source_frame_id: 0,
        bottleneck_since_us: 0,
        bottleneck_age_us: 0,
        reset_count: 0,
        recovery_count: 0,
        fatal_count: 0,
        reserved_u64: [0; 2],
    }
}

fn new_handle() -> *mut ScReceiverProgressV1 {
    let mut handle = ptr::null_mut();
    assert_eq!(
        unsafe { sc_receiver_progress_new_v1(&config(), &mut handle) },
        SC_OK
    );
    assert!(!handle.is_null());
    handle
}

fn apply(
    handle: *mut ScReceiverProgressV1,
    value: &ScReceiverProgressEventV1,
) -> ScReceiverProgressEffectV1 {
    let mut output = effect_slot();
    assert_eq!(
        unsafe { sc_receiver_progress_apply_v1(handle, value, &mut output) },
        SC_OK
    );
    output
}

fn snapshot(handle: *mut ScReceiverProgressV1, now: u64) -> ScReceiverProgressSnapshotV1 {
    let mut output = snapshot_slot();
    assert_eq!(
        unsafe { sc_receiver_progress_snapshot_v1(handle, now, &mut output) },
        SC_OK
    );
    output
}

#[test]
fn receiver_progress_ffi_layout_is_fixed_width() {
    assert_eq!(SC_RECEIVER_PROGRESS_MAX_TRACKED_FRAMES, 64);
    assert_eq!(SC_RECEIVER_PROGRESS_STAGE_COUNT, 5);
    assert_eq!(SC_RECEIVER_PROGRESS_TRANSITION_COUNT, 4);
    assert_eq!(SC_RECEIVER_PROGRESS_IGNORE_REASON_COUNT, 9);
    assert_eq!(size_of::<ScReceiverProgressConfigV1>(), 32);
    assert_eq!(size_of::<ScReceiverProgressEventV1>(), 56);
    assert_eq!(size_of::<ScReceiverProgressEffectV1>(), 72);
    assert_eq!(size_of::<ScReceiverProgressSnapshotV1>(), 384);
    assert_eq!(align_of::<ScReceiverProgressConfigV1>(), 8);
    assert_eq!(align_of::<ScReceiverProgressEventV1>(), 8);
    assert_eq!(align_of::<ScReceiverProgressEffectV1>(), 8);
    assert_eq!(align_of::<ScReceiverProgressSnapshotV1>(), 8);
    assert_eq!(
        offset_of!(ScReceiverProgressEventV1, session_generation),
        24
    );
    assert_eq!(
        offset_of!(ScReceiverProgressEffectV1, session_generation),
        40
    );
    assert_eq!(offset_of!(ScReceiverProgressSnapshotV1, stage_counts), 64);
    assert_eq!(
        offset_of!(ScReceiverProgressSnapshotV1, ignored_counts),
        248
    );
    assert_eq!(
        offset_of!(ScReceiverProgressSnapshotV1, bottleneck_source_frame_id),
        320
    );
    assert_eq!(offset_of!(ScReceiverProgressSnapshotV1, reserved_u64), 368);
}

#[test]
fn pull_abi_reports_the_exact_receiver_pipeline_breakpoint() {
    let handle = new_handle();
    let mut received = event(SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE);
    received.anchor = 1;
    received.source_frame_id = 40;
    let received_effect = apply(handle, &received);
    assert_eq!(
        received_effect.effect_type,
        SC_RECEIVER_PROGRESS_EFFECT_STAGE_RECORDED
    );
    assert_eq!(
        received_effect.flags,
        SC_RECEIVER_PROGRESS_EFFECT_FLAG_TRACKED
    );

    let waiting = snapshot(handle, 150);
    assert_eq!(waiting.phase, SC_RECEIVER_PROGRESS_PHASE_AWAITING_ANCHOR);
    assert_eq!(
        waiting.bottleneck_stage,
        SC_RECEIVER_PROGRESS_BOTTLENECK_DECODER_SUBMIT
    );
    assert_eq!(waiting.bottleneck_source_frame_id, 40);
    assert_eq!(waiting.bottleneck_since_us, 110);
    assert_eq!(waiting.bottleneck_age_us, 40);

    for (event_type, observed_at_us) in [
        (SC_RECEIVER_PROGRESS_EVENT_DECODER_SUBMIT, 120),
        (SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT, 130),
        (SC_RECEIVER_PROGRESS_EVENT_RENDER_CALLED, 135),
        (SC_RECEIVER_PROGRESS_EVENT_PRESENTED, 140),
    ] {
        let mut value = event(event_type);
        value.source_frame_id = 40;
        value.observed_at_us = observed_at_us;
        let effect = apply(handle, &value);
        if event_type == SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT {
            assert_eq!(
                effect.flags,
                SC_RECEIVER_PROGRESS_EFFECT_FLAG_TRACKED
                    | SC_RECEIVER_PROGRESS_EFFECT_FLAG_ANCHOR_ACTIVATED
            );
        }
    }

    let complete = snapshot(handle, 145);
    assert_eq!(complete.phase, SC_RECEIVER_PROGRESS_PHASE_ACTIVE);
    assert_eq!(complete.stage_counts, [1; 5]);
    assert_eq!(complete.latest_source_frame_ids, [40; 5]);
    assert_eq!(complete.last_stage_latency_us, [10, 10, 5, 5]);
    assert_eq!(
        complete.bottleneck_stage,
        SC_RECEIVER_PROGRESS_BOTTLENECK_NONE
    );
    assert_eq!(unsafe { sc_receiver_progress_free_v1(handle) }, SC_OK);
}

#[test]
fn observation_ended_is_additive_layout_stable_and_does_not_fake_presented() {
    let handle = new_handle();
    for source in 1..=96_u64 {
        let start = 100 + source * 50;
        let mut received = event(SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE);
        received.anchor = u32::from(source == 1);
        received.source_frame_id = source;
        received.observed_at_us = start;
        apply(handle, &received);
        for (event_type, offset) in [
            (SC_RECEIVER_PROGRESS_EVENT_DECODER_SUBMIT, 10),
            (SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT, 20),
            (SC_RECEIVER_PROGRESS_EVENT_RENDER_CALLED, 30),
        ] {
            let mut value = event(event_type);
            value.source_frame_id = source;
            value.observed_at_us = start + offset;
            apply(handle, &value);
        }
        let mut ended = event(SC_RECEIVER_PROGRESS_EVENT_OBSERVATION_ENDED);
        ended.source_frame_id = source;
        ended.observed_at_us = start + 31;
        let effect = apply(handle, &ended);
        assert_eq!(
            effect.effect_type,
            SC_RECEIVER_PROGRESS_EFFECT_OBSERVATION_ENDED
        );
        assert_eq!(effect.stage, SC_RECEIVER_PROGRESS_STAGE_RENDER_CALLED);
        assert_eq!(effect.source_frame_id, source);
    }
    let state = snapshot(handle, 5_000);
    assert_eq!(state.stage_counts, [96, 96, 96, 96, 0]);
    assert_eq!(state.latest_source_frame_ids, [96, 96, 96, 96, 0]);
    assert_eq!(state.tracked_frames, 0);
    assert_eq!(state.in_flight_frames, 0);
    assert_eq!(state.bottleneck_stage, SC_RECEIVER_PROGRESS_BOTTLENECK_NONE);
    assert_eq!(unsafe { sc_receiver_progress_free_v1(handle) }, SC_OK);
}

#[test]
fn observation_ended_rejects_pre_render_and_is_duplicate_idempotent() {
    let handle = new_handle();
    let mut received = event(SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE);
    received.anchor = 1;
    received.source_frame_id = 1;
    apply(handle, &received);

    let mut ended = event(SC_RECEIVER_PROGRESS_EVENT_OBSERVATION_ENDED);
    ended.source_frame_id = 1;
    ended.observed_at_us = 120;
    assert_eq!(
        apply(handle, &ended).ignore_reason,
        SC_RECEIVER_PROGRESS_IGNORE_OUT_OF_ORDER
    );
    for (event_type, observed_at_us) in [
        (SC_RECEIVER_PROGRESS_EVENT_DECODER_SUBMIT, 121),
        (SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT, 130),
        (SC_RECEIVER_PROGRESS_EVENT_RENDER_CALLED, 140),
    ] {
        let mut value = event(event_type);
        value.source_frame_id = 1;
        value.observed_at_us = observed_at_us;
        apply(handle, &value);
    }
    ended.observed_at_us = 141;
    assert_eq!(
        apply(handle, &ended).effect_type,
        SC_RECEIVER_PROGRESS_EFFECT_OBSERVATION_ENDED
    );
    let before = snapshot(handle, 142).ignored_counts;
    assert_eq!(
        apply(handle, &ended).ignore_reason,
        SC_RECEIVER_PROGRESS_IGNORE_DUPLICATE
    );
    assert_eq!(snapshot(handle, 143).ignored_counts, before);
    assert_eq!(unsafe { sc_receiver_progress_free_v1(handle) }, SC_OK);
}

#[test]
fn stale_duplicate_and_out_of_order_events_are_typed_and_non_advancing() {
    let handle = new_handle();
    let mut received = event(SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE);
    received.anchor = 1;
    received.source_frame_id = 1;
    apply(handle, &received);

    let duplicate = apply(handle, &received);
    assert_eq!(
        duplicate.ignore_reason,
        SC_RECEIVER_PROGRESS_IGNORE_DUPLICATE
    );
    let mut output_first = event(SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT);
    output_first.source_frame_id = 1;
    output_first.observed_at_us = 120;
    assert_eq!(
        apply(handle, &output_first).ignore_reason,
        SC_RECEIVER_PROGRESS_IGNORE_OUT_OF_ORDER
    );
    let mut stale = event(SC_RECEIVER_PROGRESS_EVENT_DECODER_SUBMIT);
    stale.session_generation = 8;
    stale.source_frame_id = 1;
    assert_eq!(
        apply(handle, &stale).ignore_reason,
        SC_RECEIVER_PROGRESS_IGNORE_STALE_GENERATION
    );
    let state = snapshot(handle, 130);
    assert_eq!(state.stage_counts, [1, 0, 0, 0, 0]);
    assert_eq!(state.ignored_counts[1], 0);
    assert_eq!(state.ignored_counts[2], 1);
    assert_eq!(state.ignored_counts[0], 1);
    assert_eq!(unsafe { sc_receiver_progress_free_v1(handle) }, SC_OK);
}

#[test]
fn malformed_records_and_output_headers_do_not_advance_the_handle() {
    let handle = new_handle();
    let baseline = snapshot(handle, 120);
    for mutate in [
        |value: &mut ScReceiverProgressEventV1| value.anchor = 2,
        |value: &mut ScReceiverProgressEventV1| value.source_frame_id = 0,
        |value: &mut ScReceiverProgressEventV1| value.fatal_reason = 1,
        |value: &mut ScReceiverProgressEventV1| value.reserved = 1,
        |value: &mut ScReceiverProgressEventV1| value.reserved_u64 = 1,
    ] {
        let mut invalid = event(SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE);
        invalid.source_frame_id = 1;
        mutate(&mut invalid);
        let mut output = effect_slot();
        assert_eq!(
            unsafe { sc_receiver_progress_apply_v1(handle, &invalid, &mut output) },
            SC_INVALID_ARGUMENT
        );
        assert_eq!(snapshot(handle, 120), baseline);
    }

    let mut valid = event(SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE);
    valid.source_frame_id = 1;
    valid.anchor = 1;
    let mut short = effect_slot();
    short.struct_size -= 1;
    assert_eq!(
        unsafe { sc_receiver_progress_apply_v1(handle, &valid, &mut short) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(snapshot(handle, 120), baseline);
    let mut wrong = effect_slot();
    wrong.api_version += 1;
    assert_eq!(
        unsafe { sc_receiver_progress_apply_v1(handle, &valid, &mut wrong) },
        SC_UNSUPPORTED_VERSION
    );
    assert_eq!(snapshot(handle, 120), baseline);
    assert_eq!(unsafe { sc_receiver_progress_free_v1(handle) }, SC_OK);
}

#[test]
fn constructor_snapshot_and_pointer_boundaries_fail_closed() {
    for mutate in [
        |value: &mut ScReceiverProgressConfigV1| value.max_tracked_frames = 0,
        |value: &mut ScReceiverProgressConfigV1| value.max_tracked_frames = 65,
        |value: &mut ScReceiverProgressConfigV1| value.session_generation = 0,
        |value: &mut ScReceiverProgressConfigV1| value.started_at_us = 0,
        |value: &mut ScReceiverProgressConfigV1| value.reserved = 1,
    ] {
        let mut invalid = config();
        mutate(&mut invalid);
        let mut handle = ptr::dangling_mut::<ScReceiverProgressV1>();
        assert_eq!(
            unsafe { sc_receiver_progress_new_v1(&invalid, &mut handle) },
            SC_INVALID_ARGUMENT
        );
        assert!(handle.is_null());
    }
    let mut wrong = config();
    wrong.api_version += 1;
    let mut handle = ptr::null_mut();
    assert_eq!(
        unsafe { sc_receiver_progress_new_v1(&wrong, &mut handle) },
        SC_UNSUPPORTED_VERSION
    );
    assert!(handle.is_null());
    assert_eq!(
        unsafe { sc_receiver_progress_new_v1(ptr::null(), &mut handle) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_receiver_progress_new_v1(&config(), ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );

    let handle = new_handle();
    assert_eq!(
        unsafe { sc_receiver_progress_snapshot_v1(handle, 0, &mut snapshot_slot()) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_receiver_progress_snapshot_v1(handle, 120, ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );
    let bytes = [0_u8; size_of::<ScReceiverProgressEventV1>() + 1];
    let misaligned = unsafe { bytes.as_ptr().add(1).cast::<ScReceiverProgressEventV1>() };
    let mut output = effect_slot();
    assert_eq!(
        unsafe { sc_receiver_progress_apply_v1(handle, misaligned, &mut output) },
        SC_INVALID_ARGUMENT
    );

    #[repr(align(8))]
    struct Shared([u8; size_of::<ScReceiverProgressEffectV1>()]);
    let mut shared = Shared([0; size_of::<ScReceiverProgressEffectV1>()]);
    let shared_event = shared.0.as_mut_ptr().cast::<ScReceiverProgressEventV1>();
    unsafe {
        shared_event.write(ScReceiverProgressEventV1 {
            struct_size: size_of::<ScReceiverProgressEffectV1>() as u32,
            api_version: SC_API_VERSION_V1,
            event_type: SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE,
            anchor: 1,
            fatal_reason: 0,
            reserved: 0,
            session_generation: 9,
            source_frame_id: 1,
            observed_at_us: 120,
            reserved_u64: 0,
        });
    }
    assert_eq!(
        unsafe {
            sc_receiver_progress_apply_v1(
                handle,
                shared_event,
                shared.0.as_mut_ptr().cast::<ScReceiverProgressEffectV1>(),
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_receiver_progress_free_v1(ptr::null_mut()) },
        SC_OK
    );
    assert_eq!(unsafe { sc_receiver_progress_free_v1(handle) }, SC_OK);
}

#[test]
fn oversized_versioned_prefixes_preserve_future_output_bytes() {
    #[repr(C)]
    struct FutureEvent {
        known: ScReceiverProgressEventV1,
        future: [u64; 2],
    }
    #[repr(C)]
    struct FutureEffect {
        known: ScReceiverProgressEffectV1,
        future: [u64; 2],
    }
    #[repr(C)]
    struct FutureSnapshot {
        known: ScReceiverProgressSnapshotV1,
        future: [u64; 2],
    }

    let handle = new_handle();
    let mut future_event = FutureEvent {
        known: event(SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE),
        future: [11, 12],
    };
    future_event.known.struct_size = size_of::<FutureEvent>() as u32;
    future_event.known.source_frame_id = 1;
    future_event.known.anchor = 1;
    let mut future_effect = FutureEffect {
        known: effect_slot(),
        future: [21, 22],
    };
    future_effect.known.struct_size = size_of::<FutureEffect>() as u32;
    assert_eq!(
        unsafe {
            sc_receiver_progress_apply_v1(handle, &future_event.known, &mut future_effect.known)
        },
        SC_OK
    );
    assert_eq!(future_event.future, [11, 12]);
    assert_eq!(future_effect.future, [21, 22]);
    assert_eq!(
        future_effect.known.struct_size,
        size_of::<FutureEffect>() as u32
    );

    let mut future_snapshot = FutureSnapshot {
        known: snapshot_slot(),
        future: [31, 32],
    };
    future_snapshot.known.struct_size = size_of::<FutureSnapshot>() as u32;
    assert_eq!(
        unsafe { sc_receiver_progress_snapshot_v1(handle, 130, &mut future_snapshot.known) },
        SC_OK
    );
    assert_eq!(future_snapshot.future, [31, 32]);
    assert_eq!(
        future_snapshot.known.struct_size,
        size_of::<FutureSnapshot>() as u32
    );
    assert_eq!(unsafe { sc_receiver_progress_free_v1(handle) }, SC_OK);
}
