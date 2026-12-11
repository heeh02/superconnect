use superconnect_core::session::{
    decode_session_hello_wire_v1, encode_session_hello_wire_v1, SessionHelloCapsV1,
    SessionHelloProjectionV1, SessionHelloRoleV1, SessionHelloWireKindV1, SessionHelloWireV1,
};

fn hello() -> SessionHelloWireV1 {
    SessionHelloWireV1 {
        kind: SessionHelloWireKindV1::Hello,
        legacy_role: "mac".to_owned(),
        protocol_version: 2,
        auth_version: Some(1),
        record_version: Some(1),
        capability_version: Some(1),
        capability_intent_version: Some(2),
        frame_meta_version: Some(2),
        media_recovery_version: None,
        udp_video_version: Some(2),
        udp_video_port: None,
        peer_id: "sender-1".to_owned(),
        platform: Some("macos".to_owned()),
        device_name: Some("工作室 Mac".to_owned()),
        app_version: None,
        pairing_token: Some("ble-nearby-token".to_owned()),
        supported_roles: 1,
        desired_role: Some(SessionHelloRoleV1::Source),
        accepted_role: None,
        projection: Some(SessionHelloProjectionV1::Extend),
        caps: Some(SessionHelloCapsV1 {
            codecs: 1,
            max_width: Some(3840),
            max_height: Some(2160),
            screen_width: None,
            screen_height: None,
            scale: None,
            refresh_rate: None,
            refresh_rate_max: None,
            hidpi: Some(true),
            pen: None,
            hdr_hlg: None,
            hdr_pq: None,
        }),
        enrollment_key: Some([7; 65]),
        challenge: None,
        needs_pairing: None,
    }
}

fn hello_ack() -> SessionHelloWireV1 {
    SessionHelloWireV1 {
        kind: SessionHelloWireKindV1::HelloAck,
        legacy_role: "pad".to_owned(),
        protocol_version: 2,
        auth_version: Some(1),
        record_version: Some(1),
        capability_version: Some(1),
        capability_intent_version: Some(2),
        frame_meta_version: Some(2),
        media_recovery_version: Some(1),
        udp_video_version: Some(2),
        udp_video_port: Some(8890),
        peer_id: "receiver-1".to_owned(),
        platform: Some("harmonyos".to_owned()),
        device_name: Some("MatePad Pro".to_owned()),
        app_version: None,
        pairing_token: None,
        supported_roles: 2,
        desired_role: None,
        accepted_role: Some(SessionHelloRoleV1::Receiver),
        projection: None,
        caps: Some(SessionHelloCapsV1 {
            codecs: 3,
            max_width: None,
            max_height: None,
            screen_width: Some(2560),
            screen_height: Some(1600),
            scale: Some(2.0),
            refresh_rate: Some(120),
            refresh_rate_max: Some(144),
            hidpi: None,
            pen: Some(true),
            hdr_hlg: Some(true),
            hdr_pq: Some(false),
        }),
        enrollment_key: Some([9; 65]),
        challenge: Some([8; 32]),
        needs_pairing: Some(true),
    }
}

#[test]
fn hello_and_ack_round_trip_canonical_unicode_and_binary_fields() {
    let mut intent_v1 = hello();
    intent_v1.capability_intent_version = Some(1);
    for value in [hello(), intent_v1, hello_ack()] {
        let encoded = encode_session_hello_wire_v1(value.clone()).unwrap();
        assert_eq!(decode_session_hello_wire_v1(encoded.as_bytes()), Ok(value));
    }
}

#[test]
fn legacy_hello_and_exempt_ack_apply_explicit_defaults() {
    let legacy = br#"{"type":"hello","peerId":"legacy","udpVideoVersion":0,"mediaRecoveryVersion":0,"caps":{"codecs":["h264"],"maxWidth":1920,"maxHeight":1080,"hidpi":false}}"#;
    let decoded = decode_session_hello_wire_v1(legacy).unwrap();
    assert_eq!(decoded.protocol_version, 1);
    assert_eq!(decoded.legacy_role, "legacy");
    assert_eq!(decoded.udp_video_version, None);
    assert_eq!(decoded.media_recovery_version, None);
    assert_eq!(decoded.desired_role, None);

    let mut exempt = hello_ack();
    exempt.challenge = None;
    exempt.needs_pairing = None;
    exempt.enrollment_key = None;
    assert_eq!(
        decode_session_hello_wire_v1(
            encode_session_hello_wire_v1(exempt.clone())
                .unwrap()
                .as_bytes()
        ),
        Ok(exempt)
    );
}

#[test]
fn hello_wire_rejects_duplicate_unknown_role_and_inconsistent_auth_fields() {
    for invalid in [
        br#"{"type":"hello","type":"hello","role":"mac","peerId":"p"}"#.as_slice(),
        br#"{"type":"hello","role":"mac","peerId":"p","unknown":1}"#.as_slice(),
        br#"{"type":"hello","role":"mac","peerId":"p","supportedRoles":["admin"]}"#.as_slice(),
        br#"{"type":"hello_ack","role":"pad","peerId":"p","needsPairing":true}"#.as_slice(),
        br#"{"type":"hello_ack","role":"pad","peerId":"p","udpVideoVersion":0,"udpVideoPort":8890}"#.as_slice(),
    ] {
        assert!(decode_session_hello_wire_v1(invalid).is_err(), "accepted {invalid:?}");
    }
    let mut invalid = hello();
    invalid.enrollment_key = None;
    assert!(encode_session_hello_wire_v1(invalid).is_err());
    invalid = hello();
    invalid.capability_intent_version = Some(3);
    assert!(encode_session_hello_wire_v1(invalid).is_err());
}
