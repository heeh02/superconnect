use std::mem::size_of;
use superconnect_core::{
    sc_auth_wire_decode_v1, sc_auth_wire_encode_v1, ScAuthWireMessageV1, SC_API_VERSION_V1,
    SC_AUTH_WIRE_KIND_AUTH, SC_BUFFER_TOO_SMALL, SC_INVALID_ARGUMENT, SC_OK,
};

fn message() -> ScAuthWireMessageV1 {
    ScAuthWireMessageV1 {
        struct_size: size_of::<ScAuthWireMessageV1>() as u32,
        api_version: SC_API_VERSION_V1,
        kind: SC_AUTH_WIRE_KIND_AUTH,
        reserved0: [0; 7],
        proof: [7; 32],
        challenge: [8; 32],
        sealed_secret: [0; 48],
        pairing_salt: [0; 16],
        aead_nonce: [0; 12],
        reserved1: [0; 4],
    }
}

#[test]
fn auth_wire_ffi_two_call_and_decode_are_atomic() {
    let input = message();
    let mut needed = 0;
    assert_eq!(
        unsafe { sc_auth_wire_encode_v1(&input, std::ptr::null_mut(), 0, &mut needed) },
        SC_BUFFER_TOO_SMALL
    );
    let mut bytes = vec![0; needed];
    assert_eq!(
        unsafe { sc_auth_wire_encode_v1(&input, bytes.as_mut_ptr(), bytes.len(), &mut needed) },
        SC_OK
    );
    let mut output = message();
    output.kind = 99;
    output.proof = [9; 32];
    assert_eq!(
        unsafe { sc_auth_wire_decode_v1(bytes.as_ptr(), bytes.len(), &mut output) },
        SC_OK
    );
    assert_eq!(output, input);

    let before = output;
    assert_eq!(
        unsafe { sc_auth_wire_decode_v1(b"{}".as_ptr(), 2, &mut output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(output, before);
}
