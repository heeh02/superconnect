use superconnect_core::{
    decode_session_control_wire_v1, encode_session_control_wire_v1, SessionControlWireErrorV1,
    SessionControlWireKindV1, SessionControlWireV1, SESSION_CONTROL_WIRE_MAX_BYTES_V1,
};

#[test]
fn session_control_wire_round_trips_canonical_messages() {
    let messages = [
        (SessionControlWireV1::bye(), r#"{"type":"bye"}"#),
        (
            SessionControlWireV1::ping(7, Some(123_456_789)),
            r#"{"type":"ping","seq":7,"t0":123456789}"#,
        ),
        (
            SessionControlWireV1::pong(7, Some(123_456_789), Some(987_654_321), None),
            r#"{"type":"pong","seq":7,"t0":123456789,"t1":987654321}"#,
        ),
    ];
    for (message, expected) in messages {
        let encoded = encode_session_control_wire_v1(message).unwrap();
        assert_eq!(encoded, expected);
        assert_eq!(
            decode_session_control_wire_v1(encoded.as_bytes()),
            Ok(message)
        );
    }
}

#[test]
fn session_control_wire_supports_legacy_sequence_only_heartbeat() {
    for message in [
        SessionControlWireV1::ping(1, None),
        SessionControlWireV1::pong(1, None, None, None),
    ] {
        let encoded = encode_session_control_wire_v1(message).unwrap();
        assert_eq!(
            decode_session_control_wire_v1(encoded.as_bytes()),
            Ok(message)
        );
    }
}

#[test]
fn session_control_wire_rejects_invalid_shapes() {
    let invalid = [
        SessionControlWireV1::ping(0, None),
        SessionControlWireV1::pong(1, None, Some(2), None),
        SessionControlWireV1::pong(1, Some(1), None, Some(3)),
        SessionControlWireV1 {
            kind: SessionControlWireKindV1::Bye,
            sequence: 1,
            t0: None,
            t1: None,
            t2: None,
        },
        SessionControlWireV1::ping(1, Some(9_007_199_254_740_992)),
    ];
    for message in invalid {
        assert_eq!(
            encode_session_control_wire_v1(message),
            Err(SessionControlWireErrorV1::InvalidValue)
        );
    }
}

#[test]
fn session_control_wire_rejects_noncanonical_json() {
    for input in [
        br#"{"type":"ping","seq":0}"#.as_slice(),
        br#"{"type":"ping","seq":1,"t1":2}"#.as_slice(),
        br#"{"type":"pong","seq":1,"t0":1,"t2":2}"#.as_slice(),
        br#"{"type":"bye","extra":0}"#.as_slice(),
        br#"{"type":"bye","type":"bye"}"#.as_slice(),
        br#"{"type":"p\u0069ng","seq":1}"#.as_slice(),
        br#"{"type":"renamed_ping","seq":1}"#.as_slice(),
    ] {
        assert!(decode_session_control_wire_v1(input).is_err());
    }
    assert_eq!(
        decode_session_control_wire_v1(&[b' '; SESSION_CONTROL_WIRE_MAX_BYTES_V1 + 1]),
        Err(SessionControlWireErrorV1::TooLarge)
    );
}
