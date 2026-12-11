use superconnect_core::{
    decode_input_reset_wire_v1, encode_input_reset_wire_v1, InputResetWireErrorV1,
    INPUT_RESET_REASON_MAX_BYTES_V1, INPUT_RESET_WIRE_MAX_BYTES_V1,
};

#[test]
fn input_reset_wire_round_trips_platform_reasons() {
    for reason in [
        "release",
        "disconnect",
        "application_exit",
        "local_toggle",
        "session_closed",
        "fullscreen_enter",
        "fullscreen_exit",
        "pause",
        "resume",
        "right_alt",
        "focus_lost",
        "local_escape",
        "peer_request",
    ] {
        let encoded = encode_input_reset_wire_v1(reason).unwrap();
        assert_eq!(
            encoded,
            format!(r#"{{"type":"input_reset","reason":"{reason}"}}"#)
        );
        assert_eq!(decode_input_reset_wire_v1(encoded.as_bytes()), Ok(reason));
    }
}

#[test]
fn input_reset_wire_rejects_noncanonical_reasons() {
    for reason in ["", "UPPER", "has-dash", "has space", "é", "_prefix"] {
        assert_eq!(
            encode_input_reset_wire_v1(reason),
            Err(InputResetWireErrorV1::InvalidValue)
        );
    }
    assert_eq!(
        encode_input_reset_wire_v1(&"a".repeat(INPUT_RESET_REASON_MAX_BYTES_V1 + 1)),
        Err(InputResetWireErrorV1::InvalidValue)
    );
}

#[test]
fn input_reset_wire_rejects_unknown_duplicate_and_escaped_fields() {
    for invalid in [
        br#"{"type":"renamed_reset","reason":"disconnect"}"#.as_slice(),
        br#"{"type":"input_reset"}"#.as_slice(),
        br#"{"type":"input_reset","reason":1}"#.as_slice(),
        br#"{"type":"input_reset","reason":"disconnect","reason":"release"}"#.as_slice(),
        br#"{"type":"input_reset","reason":"dis\u0063onnect"}"#.as_slice(),
        br#"{"type":"input_reset","reason":"disconnect","extra":0}"#.as_slice(),
    ] {
        assert!(decode_input_reset_wire_v1(invalid).is_err());
    }
}

#[test]
fn input_reset_wire_rejects_oversize_input() {
    assert_eq!(
        decode_input_reset_wire_v1(&[b' '; INPUT_RESET_WIRE_MAX_BYTES_V1 + 1]),
        Err(InputResetWireErrorV1::TooLarge)
    );
}
