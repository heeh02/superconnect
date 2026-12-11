use std::{mem::size_of, ptr};

use superconnect_core::{
    sc_keyframe_request_wire_decode_v1, sc_keyframe_request_wire_encode_v1,
    ScKeyframeRequestWireV1, SC_API_VERSION_V1, SC_BUFFER_TOO_SMALL, SC_INVALID_ARGUMENT,
    SC_KEYFRAME_REQUEST_REASON_CONFIG_REARM, SC_KEYFRAME_REQUEST_REASON_UNSPECIFIED, SC_OK,
};

fn sample(reason: u32) -> ScKeyframeRequestWireV1 {
    ScKeyframeRequestWireV1 {
        struct_size: size_of::<ScKeyframeRequestWireV1>() as u32,
        api_version: SC_API_VERSION_V1,
        reason,
        reserved: 0,
        reserved_u64: 0,
    }
}

#[test]
fn keyframe_request_wire_ffi_layout_and_two_call_are_stable() {
    assert_eq!(size_of::<ScKeyframeRequestWireV1>(), 24);
    let value = sample(SC_KEYFRAME_REQUEST_REASON_CONFIG_REARM);
    let mut needed = 0;
    assert_eq!(
        unsafe { sc_keyframe_request_wire_encode_v1(&value, ptr::null_mut(), 0, &mut needed) },
        SC_BUFFER_TOO_SMALL
    );
    let mut output = vec![0xa5; needed];
    assert_eq!(
        unsafe {
            sc_keyframe_request_wire_encode_v1(
                &value,
                output.as_mut_ptr(),
                output.len(),
                &mut needed,
            )
        },
        SC_OK
    );
    assert_eq!(
        std::str::from_utf8(&output).unwrap(),
        r#"{"type":"request_keyframe","reason":"config_rearm"}"#
    );
}

#[test]
fn keyframe_request_wire_ffi_decode_is_atomic() {
    let input = br#"{"reason":"config_rearm","type":"request_keyframe"}"#;
    let mut output = sample(SC_KEYFRAME_REQUEST_REASON_UNSPECIFIED);
    assert_eq!(
        unsafe { sc_keyframe_request_wire_decode_v1(input.as_ptr(), input.len(), &mut output) },
        SC_OK
    );
    assert_eq!(output.reason, SC_KEYFRAME_REQUEST_REASON_CONFIG_REARM);
    let before = output;
    assert_eq!(
        unsafe { sc_keyframe_request_wire_decode_v1(b"{}".as_ptr(), 2, &mut output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(output, before);
}

#[test]
fn keyframe_request_wire_ffi_rejects_invalid_records_and_aliases() {
    let mut value = sample(99);
    let mut needed = 0;
    assert_eq!(
        unsafe { sc_keyframe_request_wire_encode_v1(&value, ptr::null_mut(), 0, &mut needed) },
        SC_INVALID_ARGUMENT
    );
    value.reason = SC_KEYFRAME_REQUEST_REASON_UNSPECIFIED;
    assert_eq!(
        unsafe {
            sc_keyframe_request_wire_encode_v1(
                &value,
                (&mut value as *mut ScKeyframeRequestWireV1).cast(),
                size_of::<ScKeyframeRequestWireV1>(),
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
}
