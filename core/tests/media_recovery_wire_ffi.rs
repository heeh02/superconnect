use std::{mem::size_of, ptr};

use superconnect_core::{
    sc_media_recovery_wire_decode_v1, sc_media_recovery_wire_encode_v1, ScMediaRecoveryWireV1,
    SC_API_VERSION_V1, SC_BUFFER_TOO_SMALL, SC_INVALID_ARGUMENT, SC_MEDIA_RECOVERY_WIRE_ANCHOR,
    SC_MEDIA_RECOVERY_WIRE_OUTPUT, SC_OK,
};

fn sample(message_type: u32) -> ScMediaRecoveryWireV1 {
    ScMediaRecoveryWireV1 {
        struct_size: size_of::<ScMediaRecoveryWireV1>() as u32,
        api_version: SC_API_VERSION_V1,
        message_type,
        reserved: 0,
        generation: 0xfeed_cafe_7654_3210,
        recovery_id: 0xffff_ffff_0000_0001,
        source_frame_id: 0x89ab_cdef,
        reserved_u64: [0; 2],
    }
}

#[test]
fn media_recovery_wire_ffi_layout_and_two_call_encode_are_stable() {
    assert_eq!(size_of::<ScMediaRecoveryWireV1>(), 56);
    let value = sample(SC_MEDIA_RECOVERY_WIRE_ANCHOR);
    let mut needed = 0;
    assert_eq!(
        unsafe { sc_media_recovery_wire_encode_v1(&value, ptr::null_mut(), 0, &mut needed) },
        SC_BUFFER_TOO_SMALL
    );
    let mut output = vec![0xa5; needed];
    assert_eq!(
        unsafe {
            sc_media_recovery_wire_encode_v1(&value, output.as_mut_ptr(), output.len(), &mut needed)
        },
        SC_OK
    );
    assert_eq!(output.len(), needed);
    assert_eq!(
        std::str::from_utf8(&output).unwrap(),
        r#"{"type":"recovery_anchor","schemaVersion":1,"streamGenerationHi":4276996862,"streamGenerationLo":1985229328,"recoveryIdHi":4294967295,"recoveryIdLo":1,"sourceFrameId":2309737967}"#
    );
}

#[test]
fn media_recovery_wire_ffi_decode_commits_only_on_success() {
    let input = br#"{"type":"anchor_output","schemaVersion":1,"streamGenerationHi":3,"streamGenerationLo":4,"recoveryIdHi":5,"recoveryIdLo":6,"sourceFrameId":7}"#;
    let mut output = sample(SC_MEDIA_RECOVERY_WIRE_ANCHOR);
    assert_eq!(
        unsafe { sc_media_recovery_wire_decode_v1(input.as_ptr(), input.len(), &mut output) },
        SC_OK
    );
    assert_eq!(output.message_type, SC_MEDIA_RECOVERY_WIRE_OUTPUT);
    assert_eq!(output.generation, 0x0000_0003_0000_0004);
    assert_eq!(output.recovery_id, 0x0000_0005_0000_0006);
    assert_eq!(output.source_frame_id, 7);
    let before = output;
    let invalid = br#"{"type":"anchor_output"}"#;
    assert_eq!(
        unsafe { sc_media_recovery_wire_decode_v1(invalid.as_ptr(), invalid.len(), &mut output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(output, before);
}

#[test]
fn media_recovery_wire_ffi_rejects_invalid_pointers_values_and_aliasing() {
    let mut value = sample(SC_MEDIA_RECOVERY_WIRE_ANCHOR);
    let mut needed = 99;
    assert_eq!(
        unsafe { sc_media_recovery_wire_encode_v1(ptr::null(), ptr::null_mut(), 0, &mut needed) },
        SC_INVALID_ARGUMENT
    );
    value.reserved = 1;
    assert_eq!(
        unsafe { sc_media_recovery_wire_encode_v1(&value, ptr::null_mut(), 0, &mut needed) },
        SC_INVALID_ARGUMENT
    );
    value.reserved = 0;
    assert_eq!(
        unsafe {
            sc_media_recovery_wire_encode_v1(
                &value,
                (&mut value as *mut ScMediaRecoveryWireV1).cast(),
                size_of::<ScMediaRecoveryWireV1>(),
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
}
