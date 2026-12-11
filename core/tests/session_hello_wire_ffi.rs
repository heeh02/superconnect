use std::{mem::size_of, ptr};

use superconnect_core::{
    sc_session_hello_wire_decode_v1, sc_session_hello_wire_encode_v1, ScSessionHelloTextV1,
    ScSessionHelloWireV1, SC_API_VERSION_V1, SC_BUFFER_TOO_SMALL, SC_INVALID_ARGUMENT, SC_OK,
    SC_SESSION_HELLO_CAP_HIDPI_V1, SC_SESSION_HELLO_CAP_MAX_HEIGHT_V1,
    SC_SESSION_HELLO_CAP_MAX_WIDTH_V1, SC_SESSION_HELLO_CAP_VALUE_HIDPI_V1,
    SC_SESSION_HELLO_CODEC_H264_V1, SC_SESSION_HELLO_FIELD_CAPS_V1,
    SC_SESSION_HELLO_FIELD_ENROLLMENT_KEY_V1, SC_SESSION_HELLO_KIND_HELLO_V1,
    SC_SESSION_HELLO_PROJECTION_EXTEND_V1, SC_SESSION_HELLO_ROLE_SOURCE_V1,
};

fn text(value: &str) -> ScSessionHelloTextV1 {
    let mut output = ScSessionHelloTextV1 {
        length: value.len() as u32,
        bytes: [0; 128],
    };
    output.bytes[..value.len()].copy_from_slice(value.as_bytes());
    output
}

fn hello() -> ScSessionHelloWireV1 {
    ScSessionHelloWireV1 {
        struct_size: size_of::<ScSessionHelloWireV1>() as u32,
        api_version: SC_API_VERSION_V1,
        kind: SC_SESSION_HELLO_KIND_HELLO_V1,
        supported_roles: SC_SESSION_HELLO_ROLE_SOURCE_V1,
        presence: SC_SESSION_HELLO_FIELD_CAPS_V1 | SC_SESSION_HELLO_FIELD_ENROLLMENT_KEY_V1,
        protocol_version: 2,
        auth_version: 1,
        record_version: 1,
        capability_version: 1,
        capability_intent_version: 2,
        frame_meta_version: 2,
        media_recovery_version: 0,
        udp_video_version: 2,
        udp_video_port: 0,
        reserved0: 0,
        desired_role: SC_SESSION_HELLO_ROLE_SOURCE_V1,
        accepted_role: 0,
        projection: SC_SESSION_HELLO_PROJECTION_EXTEND_V1,
        codecs: SC_SESSION_HELLO_CODEC_H264_V1,
        caps_presence: SC_SESSION_HELLO_CAP_MAX_WIDTH_V1
            | SC_SESSION_HELLO_CAP_MAX_HEIGHT_V1
            | SC_SESSION_HELLO_CAP_HIDPI_V1,
        caps_values: SC_SESSION_HELLO_CAP_VALUE_HIDPI_V1,
        max_width: 3840,
        max_height: 2160,
        screen_width: 0,
        screen_height: 0,
        refresh_rate: 0,
        refresh_rate_max: 0,
        reserved_scale: 0,
        scale: 0.0,
        legacy_role: text("mac"),
        peer_id: text("sender-1"),
        platform: text("macos"),
        device_name: text("Mac"),
        app_version: ScSessionHelloTextV1 {
            length: 0,
            bytes: [0; 128],
        },
        pairing_token: text("ble-nearby-token"),
        enrollment_key: [7; 65],
        challenge: [0; 32],
        needs_pairing: 0,
        reserved1: [0; 6],
        reserved2: 0,
    }
}

#[test]
fn hello_wire_ffi_two_call_round_trip_is_atomic() {
    println!(
        "hello wire size={} legacy={} tail={}",
        size_of::<ScSessionHelloWireV1>(),
        std::mem::offset_of!(ScSessionHelloWireV1, legacy_role),
        std::mem::offset_of!(ScSessionHelloWireV1, reserved2),
    );
    let input = hello();
    let mut needed = 0;
    assert_eq!(
        unsafe { sc_session_hello_wire_encode_v1(&input, ptr::null_mut(), 0, &mut needed) },
        SC_BUFFER_TOO_SMALL
    );
    let mut bytes = vec![0; needed];
    assert_eq!(
        unsafe {
            sc_session_hello_wire_encode_v1(&input, bytes.as_mut_ptr(), bytes.len(), &mut needed)
        },
        SC_OK
    );
    let mut output = hello();
    output.peer_id = text("untouched");
    assert_eq!(
        unsafe { sc_session_hello_wire_decode_v1(bytes.as_ptr(), bytes.len(), &mut output) },
        SC_OK
    );
    assert_eq!(output, input);

    let before = output;
    assert_eq!(
        unsafe { sc_session_hello_wire_decode_v1(b"{}".as_ptr(), 2, &mut output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(output, before);
}

#[test]
fn hello_wire_ffi_rejects_nonzero_tails_and_aliases() {
    let mut input = hello();
    input.peer_id.bytes[127] = 1;
    let mut needed = 91;
    assert_eq!(
        unsafe { sc_session_hello_wire_encode_v1(&input, ptr::null_mut(), 0, &mut needed) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(needed, 91);

    input = hello();
    assert_eq!(
        unsafe {
            sc_session_hello_wire_encode_v1(
                &input,
                (&mut input as *mut ScSessionHelloWireV1).cast(),
                size_of::<ScSessionHelloWireV1>(),
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
}
