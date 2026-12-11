use std::mem::size_of;

use superconnect_core::*;

fn output() -> ScControlEnvelopeV1 {
    ScControlEnvelopeV1 {
        struct_size: size_of::<ScControlEnvelopeV1>() as u32,
        api_version: SC_API_VERSION_V1,
        ..ScControlEnvelopeV1::default()
    }
}

#[test]
fn ffi_returns_typed_identity_and_preserves_output_on_failures() {
    let wire = br#"{"type":"recovery_anchor","schemaVersion":1,"streamGenerationHi":1,"streamGenerationLo":2,"recoveryIdHi":3,"recoveryIdLo":4,"sourceFrameId":5}"#;
    let mut value = output();
    assert_eq!(
        unsafe { sc_control_envelope_decode_v1(wire.as_ptr(), wire.len(), &mut value) },
        SC_OK
    );
    assert_eq!(value.kind, SC_CONTROL_KIND_RECOVERY_ANCHOR_V1);
    assert_eq!(value.generation, (1_u64 << 32) | 2);
    assert_eq!(value.operation, (3_u64 << 32) | 4);
    assert_eq!(value.value0, 5);
    assert_eq!(value.reserved0, 0);
    assert_eq!(value.reserved1, 0);

    let before = value;
    let unknown = br#"{"type":"future"}"#;
    assert_eq!(
        unsafe { sc_control_envelope_decode_v1(unknown.as_ptr(), unknown.len(), &mut value) },
        SC_UNSUPPORTED_VERSION
    );
    assert_eq!(value, before);
    let malformed = br#"{"type":"video_epoch","videoEpoch":1}"#;
    assert_eq!(
        unsafe { sc_control_envelope_decode_v1(malformed.as_ptr(), malformed.len(), &mut value) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(value, before);
    let mut claimed = 0xfeed_beef;
    assert_eq!(
        unsafe {
            sc_control_envelope_claim_kind_v1(malformed.as_ptr(), malformed.len(), &mut claimed)
        },
        SC_OK
    );
    assert_eq!(claimed, SC_CONTROL_KIND_VIDEO_EPOCH_V1);
    let claimed_before = claimed;
    assert_eq!(
        unsafe { sc_control_envelope_claim_kind_v1(unknown.as_ptr(), unknown.len(), &mut claimed) },
        SC_UNSUPPORTED_VERSION
    );
    assert_eq!(claimed, claimed_before);
}

#[test]
fn ffi_checks_version_alignment_aliasing_and_null_contracts() {
    let wire = br#"{"type":"bye"}"#;
    let mut value = output();
    value.api_version = 2;
    assert_eq!(
        unsafe { sc_control_envelope_decode_v1(wire.as_ptr(), wire.len(), &mut value) },
        SC_UNSUPPORTED_VERSION
    );
    value = output();
    assert_eq!(
        unsafe { sc_control_envelope_decode_v1(std::ptr::null(), 1, &mut value) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_control_envelope_decode_v1(wire.as_ptr(), wire.len(), std::ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );
}

#[test]
fn ffi_caps_text_error_and_epoch_projections_are_exact() {
    let mut caps = ScControlCapsUpdateV1 {
        struct_size: size_of::<ScControlCapsUpdateV1>() as u32,
        api_version: SC_API_VERSION_V1,
        presence: SC_CONTROL_CAPS_FIELD_SCALE_V1
            | SC_CONTROL_CAPS_FIELD_REFRESH_RATE_V1
            | SC_CONTROL_CAPS_FIELD_PEN_V1,
        codecs: 3,
        values: SC_CONTROL_CAPS_VALUE_PEN_V1,
        screen_width: 1920,
        screen_height: 1080,
        refresh_rate: 120,
        scale: 2.0,
        ..ScControlCapsUpdateV1::default()
    };
    let mut needed = 0;
    assert_eq!(
        unsafe {
            sc_control_caps_update_wire_encode_v1(&caps, std::ptr::null_mut(), 0, &mut needed)
        },
        SC_BUFFER_TOO_SMALL
    );
    let mut wire = vec![0; needed];
    assert_eq!(
        unsafe {
            sc_control_caps_update_wire_encode_v1(&caps, wire.as_mut_ptr(), wire.len(), &mut needed)
        },
        SC_OK
    );
    let expected = caps;
    caps = ScControlCapsUpdateV1 {
        struct_size: size_of::<ScControlCapsUpdateV1>() as u32,
        api_version: SC_API_VERSION_V1,
        ..ScControlCapsUpdateV1::default()
    };
    assert_eq!(
        unsafe { sc_control_caps_update_wire_decode_v1(wire.as_ptr(), wire.len(), &mut caps) },
        SC_OK
    );
    assert_eq!(caps, expected);

    let text = "你好".as_bytes();
    needed = 0;
    assert_eq!(
        unsafe {
            sc_control_text_wire_encode_v1(
                text.as_ptr(),
                text.len(),
                std::ptr::null_mut(),
                0,
                &mut needed,
            )
        },
        SC_BUFFER_TOO_SMALL
    );
    wire.resize(needed, 0);
    assert_eq!(
        unsafe {
            sc_control_text_wire_encode_v1(
                text.as_ptr(),
                text.len(),
                wire.as_mut_ptr(),
                wire.len(),
                &mut needed,
            )
        },
        SC_OK
    );
    let mut decoded = vec![0; text.len()];
    assert_eq!(
        unsafe {
            sc_control_text_wire_decode_v1(
                wire.as_ptr(),
                wire.len(),
                decoded.as_mut_ptr(),
                decoded.len(),
                &mut needed,
            )
        },
        SC_OK
    );
    assert_eq!(decoded, text);

    needed = 0;
    assert_eq!(
        unsafe {
            sc_control_error_wire_encode_v1(
                SC_CONTROL_ERROR_REASON_VERSION_MISMATCH_V1,
                std::ptr::null_mut(),
                0,
                &mut needed,
            )
        },
        SC_BUFFER_TOO_SMALL
    );
    wire.resize(needed, 0);
    assert_eq!(
        unsafe {
            sc_control_error_wire_encode_v1(
                SC_CONTROL_ERROR_REASON_VERSION_MISMATCH_V1,
                wire.as_mut_ptr(),
                wire.len(),
                &mut needed,
            )
        },
        SC_OK
    );
    assert_eq!(
        std::str::from_utf8(&wire).unwrap(),
        "{\"type\":\"error\",\"code\":\"version_mismatch\",\"message\":\"version_mismatch\"}"
    );

    needed = 0;
    assert_eq!(
        unsafe {
            sc_control_session_fatal_error_wire_encode_v1(
                SC_SESSION_FATAL_CREDENTIAL_UNAVAILABLE,
                std::ptr::null_mut(),
                0,
                &mut needed,
            )
        },
        SC_BUFFER_TOO_SMALL
    );
    wire.resize(needed, 0);
    assert_eq!(
        unsafe {
            sc_control_session_fatal_error_wire_encode_v1(
                SC_SESSION_FATAL_CREDENTIAL_UNAVAILABLE,
                wire.as_mut_ptr(),
                wire.len(),
                &mut needed,
            )
        },
        SC_OK
    );
    assert_eq!(
        std::str::from_utf8(&wire).unwrap(),
        "{\"type\":\"error\",\"reason\":\"credential_unavailable\",\"message\":\"credential_unavailable\"}"
    );
    assert_eq!(
        unsafe {
            sc_control_session_fatal_error_wire_encode_v1(
                SC_SESSION_FATAL_TRANSPORT_FAILED,
                std::ptr::null_mut(),
                0,
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );

    needed = 0;
    assert_eq!(
        unsafe {
            sc_control_video_epoch_wire_encode_v1(7, 9, std::ptr::null_mut(), 0, &mut needed)
        },
        SC_BUFFER_TOO_SMALL
    );
}
