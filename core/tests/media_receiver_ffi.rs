use std::{
    mem::{offset_of, size_of},
    ptr,
};
use superconnect_core::*;

fn config() -> ScMediaReceiverConfigV1 {
    ScMediaReceiverConfigV1 {
        struct_size: 24,
        api_version: 1,
        decoder_generation: 1,
        reserved: 0,
    }
}
fn input(event_type: u32) -> ScMediaReceiverEventV1 {
    ScMediaReceiverEventV1 {
        struct_size: 56,
        api_version: 1,
        event_type,
        keyframe: 0,
        decoder_generation: 2,
        stream_epoch: 7,
        recovery_id: 3,
        source_frame_id: 10,
        reserved: 0,
    }
}
fn frame() -> ScMediaReceiverEventV1 {
    ScMediaReceiverEventV1 {
        decoder_generation: 1,
        keyframe: 1,
        recovery_id: 0,
        ..input(SC_MEDIA_RECEIVER_EVENT_FRAME)
    }
}
fn slot() -> ScMediaReceiverResultV1 {
    ScMediaReceiverResultV1 {
        struct_size: 56,
        api_version: 1,
        kind: u32::MAX,
        reason: u32::MAX,
        decoder_generation: u64::MAX,
        stream_epoch: u64::MAX,
        recovery_id: u64::MAX,
        source_frame_id: u64::MAX,
        reserved: u64::MAX,
    }
}
struct Owner(*mut ScMediaReceiverV1);
impl Owner {
    fn new() -> Self {
        let mut handle = ptr::null_mut();
        assert_eq!(
            unsafe { sc_media_receiver_new_v1(&config(), &mut handle) },
            SC_OK
        );
        assert!(!handle.is_null());
        Self(handle)
    }
    fn apply(&self, event: ScMediaReceiverEventV1) -> ScMediaReceiverResultV1 {
        let mut out = slot();
        assert_eq!(
            unsafe { sc_media_receiver_apply_v1(self.0, &event, &mut out) },
            SC_OK
        );
        out
    }
}
impl Drop for Owner {
    fn drop(&mut self) {
        assert_eq!(unsafe { sc_media_receiver_free_v1(self.0) }, SC_OK);
    }
}

#[test]
fn fixed_layout_and_pending_bound_ack_roundtrip() {
    assert_eq!(size_of::<ScMediaReceiverConfigV1>(), 24);
    assert_eq!(size_of::<ScMediaReceiverEventV1>(), 56);
    assert_eq!(size_of::<ScMediaReceiverResultV1>(), 56);
    assert_eq!(offset_of!(ScMediaReceiverEventV1, decoder_generation), 16);
    assert_eq!(offset_of!(ScMediaReceiverResultV1, source_frame_id), 40);
    let r = Owner::new();
    assert_eq!(
        r.apply(input(SC_MEDIA_RECEIVER_EVENT_MARKER)).kind,
        SC_MEDIA_RECEIVER_RESULT_PENDING
    );
    let bound = r.apply(frame());
    assert_eq!(bound.kind, SC_MEDIA_RECEIVER_RESULT_BOUND);
    assert_eq!(
        (
            bound.decoder_generation,
            bound.stream_epoch,
            bound.recovery_id,
            bound.source_frame_id
        ),
        (2, 7, 3, 10)
    );
    assert_eq!(bound.reserved, 0);
    assert_eq!(
        r.apply(input(SC_MEDIA_RECEIVER_EVENT_ACCEPTED)).kind,
        SC_MEDIA_RECEIVER_RESULT_ACCEPTED_ACK
    );
    assert_eq!(
        r.apply(input(SC_MEDIA_RECEIVER_EVENT_OUTPUT)).kind,
        SC_MEDIA_RECEIVER_RESULT_OUTPUT_ACK
    );
    let duplicate = r.apply(input(SC_MEDIA_RECEIVER_EVENT_OUTPUT));
    assert_eq!(duplicate.kind, SC_MEDIA_RECEIVER_RESULT_IGNORED);
    assert_eq!(
        duplicate.decoder_generation
            | duplicate.stream_epoch
            | duplicate.recovery_id
            | duplicate.source_frame_id
            | duplicate.reserved,
        0
    );
}

#[test]
fn invalid_records_and_short_output_do_not_advance_state_or_touch_output() {
    let r = Owner::new();
    let good = input(SC_MEDIA_RECEIVER_EVENT_MARKER);
    let cases = [
        ScMediaReceiverEventV1 {
            reserved: 1,
            ..good
        },
        ScMediaReceiverEventV1 {
            decoder_generation: 0,
            ..good
        },
        ScMediaReceiverEventV1 {
            keyframe: 1,
            ..good
        },
        ScMediaReceiverEventV1 {
            event_type: 99,
            ..good
        },
        ScMediaReceiverEventV1 {
            recovery_id: 1,
            ..frame()
        },
        ScMediaReceiverEventV1 {
            keyframe: 2,
            ..frame()
        },
        ScMediaReceiverEventV1 {
            event_type: SC_MEDIA_RECEIVER_EVENT_DECODER_RESET,
            ..good
        },
        ScMediaReceiverEventV1 {
            struct_size: 8,
            ..good
        },
    ];
    for bad in cases {
        let mut out = slot();
        let before = out;
        assert_eq!(
            unsafe { sc_media_receiver_apply_v1(r.0, &bad, &mut out) },
            SC_INVALID_ARGUMENT
        );
        assert_eq!(out, before);
    }
    for (size, version, expected) in [(8, 1, SC_INVALID_ARGUMENT), (56, 2, SC_UNSUPPORTED_VERSION)]
    {
        let mut out = ScMediaReceiverResultV1 {
            struct_size: size,
            api_version: version,
            ..slot()
        };
        let before = out;
        assert_eq!(
            unsafe { sc_media_receiver_apply_v1(r.0, &good, &mut out) },
            expected
        );
        assert_eq!(out, before);
    }
    assert_eq!(r.apply(good).kind, SC_MEDIA_RECEIVER_RESULT_PENDING);
    assert_eq!(r.apply(frame()).kind, SC_MEDIA_RECEIVER_RESULT_BOUND);
}

#[test]
fn pointer_alias_and_alignment_rejected_without_consuming_valid_marker() {
    let r = Owner::new();
    let mut event = input(SC_MEDIA_RECEIVER_EVENT_MARKER);
    let before = event;
    let p = &mut event as *mut ScMediaReceiverEventV1;
    assert_eq!(
        unsafe { sc_media_receiver_apply_v1(r.0, p, p.cast()) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(event, before);
    let mut out = slot();
    assert_eq!(
        unsafe { sc_media_receiver_apply_v1(r.0, ptr::null(), &mut out) },
        SC_INVALID_ARGUMENT
    );
    let misaligned = unsafe { p.cast::<u8>().add(1).cast() };
    assert_eq!(
        unsafe { sc_media_receiver_apply_v1(r.0, misaligned, &mut out) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(out, slot());
    assert_eq!(r.apply(event).kind, SC_MEDIA_RECEIVER_RESULT_PENDING);
}

#[test]
fn caller_extended_record_tail_is_preserved() {
    #[repr(C)]
    struct Extended {
        prefix: ScMediaReceiverResultV1,
        tail: [u64; 2],
    }
    let r = Owner::new();
    let mut out = Extended {
        prefix: slot(),
        tail: [91, 92],
    };
    out.prefix.struct_size = size_of::<Extended>() as u32;
    assert_eq!(
        unsafe { sc_media_receiver_apply_v1(r.0, &frame(), &mut out.prefix) },
        SC_OK
    );
    assert_eq!(out.prefix.struct_size, size_of::<Extended>() as u32);
    assert_eq!(out.tail, [91, 92]);
    assert_eq!(out.prefix.kind, SC_MEDIA_RECEIVER_RESULT_IGNORED);
}

#[test]
fn constructor_failure_preserves_output_and_null_free_is_valid() {
    let mut handle = ptr::null_mut();
    for bad in [
        ScMediaReceiverConfigV1 {
            reserved: 1,
            ..config()
        },
        ScMediaReceiverConfigV1 {
            decoder_generation: 0,
            ..config()
        },
    ] {
        assert_eq!(
            unsafe { sc_media_receiver_new_v1(&bad, &mut handle) },
            SC_INVALID_ARGUMENT
        );
        assert!(handle.is_null());
    }
    assert_eq!(unsafe { sc_media_receiver_free_v1(ptr::null_mut()) }, SC_OK);
}

#[test]
fn receiver_acks_use_existing_canonical_wire_without_identity_loss() {
    let r = Owner::new();
    let marker = ScMediaReceiverEventV1 {
        stream_epoch: u64::MAX,
        recovery_id: u64::MAX,
        source_frame_id: u32::MAX as u64,
        ..input(SC_MEDIA_RECEIVER_EVENT_MARKER)
    };
    r.apply(marker);
    r.apply(ScMediaReceiverEventV1 {
        stream_epoch: marker.stream_epoch,
        source_frame_id: marker.source_frame_id,
        ..frame()
    });
    let ack = r.apply(ScMediaReceiverEventV1 {
        event_type: SC_MEDIA_RECEIVER_EVENT_ACCEPTED,
        ..marker
    });
    let wire = ScMediaRecoveryWireV1 {
        struct_size: size_of::<ScMediaRecoveryWireV1>() as u32,
        api_version: 1,
        message_type: SC_MEDIA_RECOVERY_WIRE_ACCEPTED,
        reserved: 0,
        generation: ack.stream_epoch,
        recovery_id: ack.recovery_id,
        source_frame_id: ack.source_frame_id,
        reserved_u64: [0; 2],
    };
    let mut bytes = [0u8; 512];
    let mut needed = 0;
    assert_eq!(
        unsafe {
            sc_media_recovery_wire_encode_v1(&wire, bytes.as_mut_ptr(), bytes.len(), &mut needed)
        },
        SC_OK
    );
    let mut decoded = wire;
    decoded.generation = 1;
    assert_eq!(
        unsafe { sc_media_recovery_wire_decode_v1(bytes.as_ptr(), needed, &mut decoded) },
        SC_OK
    );
    assert_eq!(decoded, wire);
}
