use superconnect_core::media_recovery::{
    decode_keyframe_request_wire_v1, encode_keyframe_request_wire_v1, KeyframeRequestReasonV1,
    KeyframeRequestWireErrorV1, KEYFRAME_REQUEST_WIRE_MAX_BYTES_V1,
};

#[test]
fn keyframe_request_wire_preserves_fieldless_compatibility() {
    let encoded = encode_keyframe_request_wire_v1(KeyframeRequestReasonV1::Unspecified).unwrap();
    assert_eq!(encoded, r#"{"type":"request_keyframe"}"#);
    assert_eq!(
        decode_keyframe_request_wire_v1(encoded.as_bytes()),
        Ok(KeyframeRequestReasonV1::Unspecified)
    );
}

#[test]
fn keyframe_request_wire_round_trips_every_reason() {
    for (reason, name) in [
        (KeyframeRequestReasonV1::UdpGap, "udp_gap"),
        (
            KeyframeRequestReasonV1::UdpReassemblyOverflow,
            "udp_reassembly_overflow",
        ),
        (KeyframeRequestReasonV1::UdpAuth, "udp_auth"),
        (KeyframeRequestReasonV1::DecoderBacklog, "decoder_backlog"),
        (
            KeyframeRequestReasonV1::DecoderInputFailure,
            "decoder_input_failure",
        ),
        (
            KeyframeRequestReasonV1::DecoderNotReady,
            "decoder_not_ready",
        ),
        (KeyframeRequestReasonV1::DecoderError, "decoder_error"),
        (KeyframeRequestReasonV1::ConfigRearm, "config_rearm"),
    ] {
        let encoded = encode_keyframe_request_wire_v1(reason).unwrap();
        assert_eq!(
            encoded,
            format!(r#"{{"type":"request_keyframe","reason":"{name}"}}"#)
        );
        assert_eq!(
            decode_keyframe_request_wire_v1(encoded.as_bytes()),
            Ok(reason)
        );
    }
}

#[test]
fn keyframe_request_wire_rejects_unknown_duplicate_and_non_string_values() {
    for invalid in [
        br#"{"type":"renamed_keyframe"}"#.as_slice(),
        br#"{"type":"request_keyframe","reason":"future_reason"}"#.as_slice(),
        br#"{"type":"request_keyframe","reason":1}"#.as_slice(),
        br#"{"type":"request_keyframe","type":"request_keyframe"}"#.as_slice(),
        br#"{"type":"request_keyframe","extra":"udp_gap"}"#.as_slice(),
    ] {
        assert!(decode_keyframe_request_wire_v1(invalid).is_err());
    }
}

#[test]
fn keyframe_request_wire_rejects_invalid_syntax_and_oversize() {
    assert!(decode_keyframe_request_wire_v1(br#"{"type":"request_keyframe",}"#).is_err());
    assert_eq!(
        decode_keyframe_request_wire_v1(&vec![b' '; KEYFRAME_REQUEST_WIRE_MAX_BYTES_V1 + 1]),
        Err(KeyframeRequestWireErrorV1::TooLarge)
    );
}
