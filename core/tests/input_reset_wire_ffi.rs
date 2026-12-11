use std::{mem::size_of, ptr};

use superconnect_core::{
    sc_input_reset_wire_decode_v1, sc_input_reset_wire_encode_v1, ScInputResetWireV1,
    SC_API_VERSION_V1, SC_BUFFER_TOO_SMALL, SC_INVALID_ARGUMENT, SC_OK,
};

fn sample(reason: &str) -> ScInputResetWireV1 {
    let mut value = ScInputResetWireV1 {
        struct_size: size_of::<ScInputResetWireV1>() as u32,
        api_version: SC_API_VERSION_V1,
        reason_size: reason.len() as u32,
        reserved: 0,
        reason: [0; 64],
        reserved_u64: 0,
    };
    value.reason[..reason.len()].copy_from_slice(reason.as_bytes());
    value
}

fn reason(value: &ScInputResetWireV1) -> &str {
    std::str::from_utf8(&value.reason[..value.reason_size as usize]).unwrap()
}

#[test]
fn input_reset_wire_ffi_layout_and_two_call_are_stable() {
    assert_eq!(size_of::<ScInputResetWireV1>(), 88);
    let value = sample("fullscreen_exit");
    let mut needed = 0;
    assert_eq!(
        unsafe { sc_input_reset_wire_encode_v1(&value, ptr::null_mut(), 0, &mut needed) },
        SC_BUFFER_TOO_SMALL
    );
    let mut output = vec![0xa5; needed];
    let capacity = output.len();
    assert_eq!(
        unsafe {
            sc_input_reset_wire_encode_v1(&value, output.as_mut_ptr(), output.len(), &mut needed)
        },
        SC_OK
    );
    assert_eq!(needed, capacity);
    assert_eq!(
        std::str::from_utf8(&output).unwrap(),
        r#"{"type":"input_reset","reason":"fullscreen_exit"}"#
    );
}

#[test]
fn input_reset_wire_ffi_decode_is_atomic() {
    let input = br#"{"reason":"right_alt","type":"input_reset"}"#;
    let mut output = sample("release");
    assert_eq!(
        unsafe { sc_input_reset_wire_decode_v1(input.as_ptr(), input.len(), &mut output) },
        SC_OK
    );
    assert_eq!(reason(&output), "right_alt");
    let before = output;
    assert_eq!(
        unsafe { sc_input_reset_wire_decode_v1(b"{}".as_ptr(), 2, &mut output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(output, before);
}

#[test]
fn input_reset_wire_ffi_rejects_invalid_records_and_aliases() {
    let mut value = sample("release");
    value.reason[value.reason_size as usize] = b'x';
    let mut needed = 0;
    assert_eq!(
        unsafe { sc_input_reset_wire_encode_v1(&value, ptr::null_mut(), 0, &mut needed) },
        SC_INVALID_ARGUMENT
    );
    value.reason[value.reason_size as usize] = 0;
    assert_eq!(
        unsafe {
            sc_input_reset_wire_encode_v1(
                &value,
                (&mut value as *mut ScInputResetWireV1).cast(),
                size_of::<ScInputResetWireV1>(),
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
}
