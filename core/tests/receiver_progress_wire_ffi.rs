use std::mem::{align_of, offset_of, size_of};
use std::ptr;

use superconnect_core::*;

fn value() -> ScReceiverProgressWireV1 {
    ScReceiverProgressWireV1 {
        struct_size: size_of::<ScReceiverProgressWireV1>() as u32,
        api_version: SC_API_VERSION_V1,
        session_generation: 7,
        awaiting_keyframe: 1,
        decoder_generation: 9,
        stage_counts: [11, 12, 13, 14],
        latest_source_frame_ids: [21, 22, 23, 24],
    }
}

fn output_slot() -> ScReceiverProgressWireV1 {
    ScReceiverProgressWireV1 {
        struct_size: size_of::<ScReceiverProgressWireV1>() as u32,
        api_version: SC_API_VERSION_V1,
        session_generation: 99,
        awaiting_keyframe: 99,
        decoder_generation: 99,
        stage_counts: [99; 4],
        latest_source_frame_ids: [99; 4],
    }
}

fn encode(input: &ScReceiverProgressWireV1) -> Vec<u8> {
    let mut needed = 0;
    assert_eq!(
        unsafe { sc_receiver_progress_wire_encode_v1(input, ptr::null_mut(), 0, &mut needed) },
        SC_BUFFER_TOO_SMALL
    );
    assert!(needed > 0 && needed <= 1024);
    let mut output = vec![0xa5; needed];
    let mut second_needed = 0;
    assert_eq!(
        unsafe {
            sc_receiver_progress_wire_encode_v1(
                input,
                output.as_mut_ptr(),
                output.len(),
                &mut second_needed,
            )
        },
        SC_OK
    );
    assert_eq!(second_needed, needed);
    output
}

#[test]
fn receiver_progress_wire_ffi_layout_is_fixed_width() {
    assert_eq!(size_of::<ScReceiverProgressWireV1>(), 72);
    assert_eq!(align_of::<ScReceiverProgressWireV1>(), 8);
    assert_eq!(offset_of!(ScReceiverProgressWireV1, decoder_generation), 16);
    assert_eq!(offset_of!(ScReceiverProgressWireV1, stage_counts), 24);
    assert_eq!(
        offset_of!(ScReceiverProgressWireV1, latest_source_frame_ids),
        56
    );
}

#[test]
fn receiver_progress_wire_ffi_two_call_round_trip_is_exact() {
    let input = value();
    let encoded = encode(&input);
    assert_eq!(
        std::str::from_utf8(&encoded).unwrap(),
        r#"{"type":"receiver_progress","schemaVersion":1,"sessionGeneration":7,"decoderGeneration":9,"receiverComplete":11,"decoderSubmitted":12,"decoderOutput":13,"renderCalled":14,"lastReceiverCompleteFrameId":21,"lastDecoderSubmittedFrameId":22,"lastDecoderOutputFrameId":23,"lastRenderCalledFrameId":24,"awaitingKeyframe":true}"#
    );
    let mut decoded = output_slot();
    assert_eq!(
        unsafe {
            sc_receiver_progress_wire_decode_v1(encoded.as_ptr(), encoded.len(), &mut decoded)
        },
        SC_OK
    );
    assert_eq!(decoded, input);
}

#[test]
fn receiver_progress_wire_ffi_small_buffer_is_atomic() {
    let input = value();
    let mut needed = 0;
    let mut output = [0xa5; 8];
    assert_eq!(
        unsafe {
            sc_receiver_progress_wire_encode_v1(
                &input,
                output.as_mut_ptr(),
                output.len(),
                &mut needed,
            )
        },
        SC_BUFFER_TOO_SMALL
    );
    assert!(needed > output.len());
    assert_eq!(output, [0xa5; 8]);
}

#[test]
fn receiver_progress_wire_ffi_rejects_invalid_values_atomically() {
    for invalid in [
        ScReceiverProgressWireV1 {
            session_generation: 0,
            ..value()
        },
        ScReceiverProgressWireV1 {
            awaiting_keyframe: 2,
            ..value()
        },
        ScReceiverProgressWireV1 {
            decoder_generation: 9_007_199_254_740_992,
            ..value()
        },
    ] {
        let mut needed = 77;
        let mut output = [0xa5; 16];
        assert_eq!(
            unsafe {
                sc_receiver_progress_wire_encode_v1(
                    &invalid,
                    output.as_mut_ptr(),
                    output.len(),
                    &mut needed,
                )
            },
            SC_INVALID_ARGUMENT
        );
        assert_eq!(needed, 77);
        assert_eq!(output, [0xa5; 16]);
    }

    let invalid = b"{}";
    let mut output = output_slot();
    let before = output;
    assert_eq!(
        unsafe {
            sc_receiver_progress_wire_decode_v1(invalid.as_ptr(), invalid.len(), &mut output)
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(output, before);
}

#[test]
fn receiver_progress_wire_ffi_rejects_version_pointer_and_alias_errors() {
    let mut wrong = value();
    wrong.api_version = 2;
    let mut needed = 0;
    assert_eq!(
        unsafe { sc_receiver_progress_wire_encode_v1(&wrong, ptr::null_mut(), 0, &mut needed) },
        SC_UNSUPPORTED_VERSION
    );
    assert_eq!(
        unsafe {
            sc_receiver_progress_wire_encode_v1(ptr::null(), ptr::null_mut(), 0, &mut needed)
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_receiver_progress_wire_encode_v1(&value(), ptr::null_mut(), 1, &mut needed) },
        SC_INVALID_ARGUMENT
    );

    let mut storage = value();
    let input = (&mut storage as *mut ScReceiverProgressWireV1).cast::<u8>();
    assert_eq!(
        unsafe {
            sc_receiver_progress_wire_decode_v1(
                input,
                size_of::<ScReceiverProgressWireV1>(),
                &mut storage,
            )
        },
        SC_INVALID_ARGUMENT
    );
}
