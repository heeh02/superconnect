use std::mem::{align_of, offset_of, size_of};
use std::ptr;

use superconnect_core::*;

fn config() -> ScReceiverPresentationConfigV1 {
    ScReceiverPresentationConfigV1 {
        struct_size: size_of::<ScReceiverPresentationConfigV1>() as u32,
        api_version: SC_API_VERSION_V1,
        input_return_supported: 1,
        initial_control: SC_RECEIVER_PRESENTATION_CONTROL_UNAVAILABLE,
        reserved_u64: 0,
    }
}

fn event(event_type: u32, generation: u64) -> ScReceiverPresentationEventV1 {
    ScReceiverPresentationEventV1 {
        struct_size: size_of::<ScReceiverPresentationEventV1>() as u32,
        api_version: SC_API_VERSION_V1,
        event_type,
        reason: SC_RECEIVER_PRESENTATION_REASON_NONE,
        first: 0,
        second: 0,
        third: 0,
        flags: 0,
        generation,
        revision: 0,
        reserved_u64: [0; 2],
    }
}

fn update_slot() -> ScReceiverPresentationUpdateV1 {
    ScReceiverPresentationUpdateV1 {
        struct_size: size_of::<ScReceiverPresentationUpdateV1>() as u32,
        api_version: SC_API_VERSION_V1,
        accepted: 0,
        changed: 0,
        rejection: 0,
        reserved: 0,
        snapshot: ScReceiverPresentationSnapshotV1::default(),
    }
}

fn snapshot_slot() -> ScReceiverPresentationSnapshotV1 {
    ScReceiverPresentationSnapshotV1 {
        struct_size: size_of::<ScReceiverPresentationSnapshotV1>() as u32,
        api_version: SC_API_VERSION_V1,
        ..ScReceiverPresentationSnapshotV1::default()
    }
}

fn new_handle() -> *mut ScReceiverPresentationV1 {
    let mut output = ptr::null_mut();
    assert_eq!(
        unsafe { sc_receiver_presentation_new_v1(&config(), &mut output) },
        SC_OK
    );
    assert!(!output.is_null());
    output
}

fn apply(
    handle: *mut ScReceiverPresentationV1,
    input: &ScReceiverPresentationEventV1,
) -> ScReceiverPresentationUpdateV1 {
    let mut output = update_slot();
    assert_eq!(
        unsafe { sc_receiver_presentation_apply_v1(handle, input, &mut output) },
        SC_OK
    );
    output
}

#[test]
fn receiver_presentation_ffi_layout_is_fixed_width() {
    assert_eq!(size_of::<ScReceiverPresentationConfigV1>(), 24);
    assert_eq!(size_of::<ScReceiverPresentationEventV1>(), 64);
    assert_eq!(size_of::<ScReceiverPresentationSnapshotV1>(), 112);
    assert_eq!(size_of::<ScReceiverPresentationUpdateV1>(), 136);
    assert_eq!(align_of::<ScReceiverPresentationEventV1>(), 8);
    assert_eq!(offset_of!(ScReceiverPresentationEventV1, generation), 32);
    assert_eq!(offset_of!(ScReceiverPresentationSnapshotV1, generation), 56);
    assert_eq!(
        offset_of!(ScReceiverPresentationSnapshotV1, video_width),
        72
    );
    assert_eq!(offset_of!(ScReceiverPresentationUpdateV1, snapshot), 24);
}

#[test]
fn pull_abi_projects_one_generation_and_rejects_stale_facts() {
    let handle = new_handle();
    assert_eq!(
        apply(
            handle,
            &event(SC_RECEIVER_PRESENTATION_EVENT_LISTENER_LISTENING, 0)
        )
        .snapshot
        .phase,
        SC_RECEIVER_PRESENTATION_PHASE_LISTENING
    );
    let admitted = apply(
        handle,
        &event(SC_RECEIVER_PRESENTATION_EVENT_ADMISSION_ACCEPTED, 7),
    );
    assert_eq!(admitted.accepted, 1);
    assert_eq!(admitted.snapshot.generation, 7);

    let mut configured = event(SC_RECEIVER_PRESENTATION_EVENT_MEDIA_CONFIGURED, 7);
    configured.first = 2880;
    configured.second = 1920;
    assert_eq!(
        apply(handle, &configured).snapshot.phase,
        SC_RECEIVER_PRESENTATION_PHASE_AWAITING_ANCHOR
    );
    let streaming = apply(
        handle,
        &event(SC_RECEIVER_PRESENTATION_EVENT_MEDIA_ANCHOR_DECODED, 7),
    );
    assert_eq!(
        streaming.snapshot.phase,
        SC_RECEIVER_PRESENTATION_PHASE_STREAMING
    );
    assert_ne!(
        streaming.snapshot.flags & SC_RECEIVER_PRESENTATION_FLAG_SHOWS_VIDEO,
        0
    );

    let stale = apply(
        handle,
        &event(SC_RECEIVER_PRESENTATION_EVENT_MEDIA_FAILED, 6),
    );
    assert_eq!(stale.accepted, 0);
    assert_eq!(
        stale.rejection,
        SC_RECEIVER_PRESENTATION_REJECT_STALE_GENERATION
    );
    assert_eq!(
        stale.snapshot.phase,
        SC_RECEIVER_PRESENTATION_PHASE_STREAMING
    );
    assert_eq!(unsafe { sc_receiver_presentation_free_v1(handle) }, SC_OK);
}

#[test]
fn malformed_records_do_not_advance_the_handle() {
    let handle = new_handle();
    let mut before = snapshot_slot();
    assert_eq!(
        unsafe { sc_receiver_presentation_snapshot_v1(handle, &mut before) },
        SC_OK
    );
    let mut invalid = event(SC_RECEIVER_PRESENTATION_EVENT_ADMISSION_ACCEPTED, 1);
    invalid.reserved_u64[0] = 1;
    let mut output = update_slot();
    assert_eq!(
        unsafe { sc_receiver_presentation_apply_v1(handle, &invalid, &mut output) },
        SC_INVALID_ARGUMENT
    );
    let mut after = snapshot_slot();
    assert_eq!(
        unsafe { sc_receiver_presentation_snapshot_v1(handle, &mut after) },
        SC_OK
    );
    assert_eq!(before, after);
    assert_eq!(unsafe { sc_receiver_presentation_free_v1(handle) }, SC_OK);
}
