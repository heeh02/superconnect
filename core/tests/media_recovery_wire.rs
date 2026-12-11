use superconnect_core::media_recovery::{
    decode_media_recovery_wire_v1, encode_media_recovery_wire_v1, MediaRecoveryWireErrorV1,
    MediaRecoveryWireTypeV1, MediaRecoveryWireV1, MEDIA_RECOVERY_WIRE_MAX_BYTES_V1,
};

fn sample(message_type: MediaRecoveryWireTypeV1) -> MediaRecoveryWireV1 {
    MediaRecoveryWireV1 {
        message_type,
        generation: 0xfeed_cafe_7654_3210,
        recovery_id: 0xffff_ffff_0000_0001,
        source_frame_id: 0x89ab_cdef,
    }
}

#[test]
fn media_recovery_wire_round_trips_all_message_types() {
    for (message_type, name) in [
        (MediaRecoveryWireTypeV1::Anchor, "recovery_anchor"),
        (MediaRecoveryWireTypeV1::Accepted, "anchor_accepted"),
        (MediaRecoveryWireTypeV1::Output, "anchor_output"),
    ] {
        let value = sample(message_type);
        let encoded = encode_media_recovery_wire_v1(value).unwrap();
        assert_eq!(
            encoded,
            format!(
                "{{\"type\":\"{name}\",\"schemaVersion\":1,\"streamGenerationHi\":4276996862,\"streamGenerationLo\":1985229328,\"recoveryIdHi\":4294967295,\"recoveryIdLo\":1,\"sourceFrameId\":2309737967}}"
            )
        );
        assert_eq!(decode_media_recovery_wire_v1(encoded.as_bytes()), Ok(value));
    }
}

#[test]
fn media_recovery_wire_accepts_reordered_fields_and_ascii_space() {
    let input = br#" { "sourceFrameId" : 7, "recoveryIdLo":6, "type":"anchor_output",
        "streamGenerationLo":4, "schemaVersion":1, "recoveryIdHi":5,
        "streamGenerationHi":3 } "#;
    assert_eq!(
        decode_media_recovery_wire_v1(input),
        Ok(MediaRecoveryWireV1 {
            message_type: MediaRecoveryWireTypeV1::Output,
            generation: 0x0000_0003_0000_0004,
            recovery_id: 0x0000_0005_0000_0006,
            source_frame_id: 7,
        })
    );
}

#[test]
fn media_recovery_wire_rejects_invalid_identity_and_type() {
    for input in [
        br#"{"type":"renamed_anchor","schemaVersion":1,"streamGenerationHi":1,"streamGenerationLo":2,"recoveryIdHi":3,"recoveryIdLo":4,"sourceFrameId":5}"#.as_slice(),
        br#"{"type":"recovery_anchor","schemaVersion":1,"streamGenerationHi":0,"streamGenerationLo":0,"recoveryIdHi":3,"recoveryIdLo":4,"sourceFrameId":5}"#.as_slice(),
        br#"{"type":"recovery_anchor","schemaVersion":1,"streamGenerationHi":1,"streamGenerationLo":2,"recoveryIdHi":0,"recoveryIdLo":0,"sourceFrameId":5}"#.as_slice(),
        br#"{"type":"recovery_anchor","schemaVersion":1,"streamGenerationHi":1,"streamGenerationLo":2,"recoveryIdHi":3,"recoveryIdLo":4,"sourceFrameId":0}"#.as_slice(),
        br#"{"type":"recovery_anchor","schemaVersion":1,"streamGenerationHi":1,"streamGenerationLo":2,"recoveryIdHi":3,"recoveryIdLo":4,"sourceFrameId":4294967296}"#.as_slice(),
    ] {
        assert_eq!(
            decode_media_recovery_wire_v1(input),
            Err(MediaRecoveryWireErrorV1::InvalidValue)
        );
    }
}

#[test]
fn media_recovery_wire_rejects_shape_spoofs_and_oversize() {
    let canonical = encode_media_recovery_wire_v1(sample(MediaRecoveryWireTypeV1::Anchor)).unwrap();
    for invalid in [
        canonical.replacen(
            "\"schemaVersion\":1",
            "\"schemaVersion\":1,\"schemaVersion\":1",
            1,
        ),
        canonical.replacen(",\"recoveryIdLo\":1", "", 1),
        canonical.replacen("\"sourceFrameId\"", "\"renamedSourceFrameId\"", 1),
        canonical.replacen(
            "\"sourceFrameId\":2309737967",
            "\"sourceFrameId\":\"2309737967\"",
            1,
        ),
    ] {
        assert!(decode_media_recovery_wire_v1(invalid.as_bytes()).is_err());
    }
    assert_eq!(
        decode_media_recovery_wire_v1(&vec![b' '; MEDIA_RECOVERY_WIRE_MAX_BYTES_V1 + 1]),
        Err(MediaRecoveryWireErrorV1::TooLarge)
    );
}
