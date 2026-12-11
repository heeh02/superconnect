use std::{mem::size_of, ptr};

use superconnect_core::{
    sc_session_control_wire_decode_v1, sc_session_control_wire_encode_v1, ScSessionControlWireV1,
    SC_API_VERSION_V1, SC_BUFFER_TOO_SMALL, SC_INVALID_ARGUMENT, SC_OK,
    SC_SESSION_CONTROL_FIELD_T0_V1, SC_SESSION_CONTROL_FIELD_T1_V1,
    SC_SESSION_CONTROL_KIND_PONG_V1,
};

fn pong() -> ScSessionControlWireV1 {
    ScSessionControlWireV1 {
        struct_size: size_of::<ScSessionControlWireV1>() as u32,
        api_version: SC_API_VERSION_V1,
        kind: SC_SESSION_CONTROL_KIND_PONG_V1,
        presence: SC_SESSION_CONTROL_FIELD_T0_V1 | SC_SESSION_CONTROL_FIELD_T1_V1,
        sequence: 7,
        t0: 123_456_789,
        t1: 987_654_321,
        t2: 0,
        reserved: 0,
    }
}

#[test]
fn session_control_wire_ffi_layout_and_two_call_are_stable() {
    assert_eq!(size_of::<ScSessionControlWireV1>(), 56);
    let value = pong();
    let mut needed = 0;
    assert_eq!(
        unsafe { sc_session_control_wire_encode_v1(&value, ptr::null_mut(), 0, &mut needed) },
        SC_BUFFER_TOO_SMALL
    );
    let mut output = vec![0xa5; needed];
    let capacity = output.len();
    assert_eq!(
        unsafe {
            sc_session_control_wire_encode_v1(
                &value,
                output.as_mut_ptr(),
                output.len(),
                &mut needed,
            )
        },
        SC_OK
    );
    assert_eq!(needed, capacity);
    assert_eq!(
        std::str::from_utf8(&output).unwrap(),
        r#"{"type":"pong","seq":7,"t0":123456789,"t1":987654321}"#
    );
}

#[test]
fn session_control_wire_ffi_decode_is_atomic() {
    let input = br#"{"seq":9,"type":"ping","t0":42}"#;
    let mut output = pong();
    assert_eq!(
        unsafe { sc_session_control_wire_decode_v1(input.as_ptr(), input.len(), &mut output) },
        SC_OK
    );
    assert_eq!(output.sequence, 9);
    assert_eq!(output.t0, 42);
    let before = output;
    assert_eq!(
        unsafe { sc_session_control_wire_decode_v1(b"{}".as_ptr(), 2, &mut output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(output, before);
}

#[test]
fn session_control_wire_ffi_rejects_invalid_records_and_aliases() {
    let mut value = pong();
    value.reserved = 1;
    let mut needed = 0;
    assert_eq!(
        unsafe { sc_session_control_wire_encode_v1(&value, ptr::null_mut(), 0, &mut needed) },
        SC_INVALID_ARGUMENT
    );
    value.reserved = 0;
    assert_eq!(
        unsafe {
            sc_session_control_wire_encode_v1(
                &value,
                (&mut value as *mut ScSessionControlWireV1).cast(),
                size_of::<ScSessionControlWireV1>(),
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
}
