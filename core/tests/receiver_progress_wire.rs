use superconnect_core::receiver_progress::{
    decode_receiver_progress_wire_v1, encode_receiver_progress_wire_v1,
    ReceiverProgressWireErrorV1, ReceiverProgressWireV1, RECEIVER_PROGRESS_WIRE_MAX_BYTES_V1,
};

fn sample() -> ReceiverProgressWireV1 {
    ReceiverProgressWireV1 {
        session_generation: 7,
        decoder_generation: 9,
        stage_counts: [11, 12, 13, 14],
        latest_source_frame_ids: [21, 22, 23, 24],
        awaiting_keyframe: true,
    }
}

#[test]
fn receiver_progress_wire_round_trips_canonical_bytes() {
    let value = sample();
    let encoded = encode_receiver_progress_wire_v1(value).unwrap();
    assert_eq!(
        encoded,
        r#"{"type":"receiver_progress","schemaVersion":1,"sessionGeneration":7,"decoderGeneration":9,"receiverComplete":11,"decoderSubmitted":12,"decoderOutput":13,"renderCalled":14,"lastReceiverCompleteFrameId":21,"lastDecoderSubmittedFrameId":22,"lastDecoderOutputFrameId":23,"lastRenderCalledFrameId":24,"awaitingKeyframe":true}"#
    );
    assert_eq!(
        decode_receiver_progress_wire_v1(encoded.as_bytes()),
        Ok(value)
    );
}

#[test]
fn receiver_progress_wire_accepts_field_order_and_ascii_space_only() {
    let reordered = br#" {
      "awaitingKeyframe" : false,
      "lastRenderCalledFrameId":24,
      "lastDecoderOutputFrameId":23,
      "lastDecoderSubmittedFrameId":22,
      "lastReceiverCompleteFrameId":21,
      "renderCalled":14,
      "decoderOutput":13,
      "decoderSubmitted":12,
      "receiverComplete":11,
      "decoderGeneration":9,
      "sessionGeneration":7,
      "schemaVersion":1,
      "type":"receiver_progress"
    } "#;
    assert_eq!(
        decode_receiver_progress_wire_v1(reordered),
        Ok(ReceiverProgressWireV1 {
            awaiting_keyframe: false,
            ..sample()
        })
    );
}

#[test]
fn receiver_progress_wire_rejects_noncanonical_or_out_of_range_values() {
    for changed in [
        r#"{"type":"receiver_progress","schemaVersion":1,"sessionGeneration":0,"decoderGeneration":9,"receiverComplete":11,"decoderSubmitted":12,"decoderOutput":13,"renderCalled":14,"lastReceiverCompleteFrameId":21,"lastDecoderSubmittedFrameId":22,"lastDecoderOutputFrameId":23,"lastRenderCalledFrameId":24,"awaitingKeyframe":true}"#,
        r#"{"type":"receiver_progress","schemaVersion":01,"sessionGeneration":7,"decoderGeneration":9,"receiverComplete":11,"decoderSubmitted":12,"decoderOutput":13,"renderCalled":14,"lastReceiverCompleteFrameId":21,"lastDecoderSubmittedFrameId":22,"lastDecoderOutputFrameId":23,"lastRenderCalledFrameId":24,"awaitingKeyframe":true}"#,
        r#"{"type":"receiver_progress","schemaVersion":1,"sessionGeneration":7,"decoderGeneration":9007199254740992,"receiverComplete":11,"decoderSubmitted":12,"decoderOutput":13,"renderCalled":14,"lastReceiverCompleteFrameId":21,"lastDecoderSubmittedFrameId":22,"lastDecoderOutputFrameId":23,"lastRenderCalledFrameId":24,"awaitingKeyframe":true}"#,
        r#"{"type":"receiver_progress","schemaVersion":1,"sessionGeneration":7,"decoderGeneration":9,"receiverComplete":11,"decoderSubmitted":12,"decoderOutput":13,"renderCalled":14,"lastReceiverCompleteFrameId":4294967296,"lastDecoderSubmittedFrameId":22,"lastDecoderOutputFrameId":23,"lastRenderCalledFrameId":24,"awaitingKeyframe":true}"#,
    ] {
        assert_eq!(
            decode_receiver_progress_wire_v1(changed.as_bytes()),
            Err(ReceiverProgressWireErrorV1::InvalidValue)
        );
    }
}

#[test]
fn receiver_progress_wire_rejects_shape_spoofs() {
    let canonical = encode_receiver_progress_wire_v1(sample()).unwrap();
    let duplicate = canonical.replacen(
        r#""schemaVersion":1"#,
        r#""schemaVersion":1,"schemaVersion":1"#,
        1,
    );
    assert_eq!(
        decode_receiver_progress_wire_v1(duplicate.as_bytes()),
        Err(ReceiverProgressWireErrorV1::DuplicateField)
    );
    let missing = canonical.replacen(",\"receiverComplete\":11", "", 1);
    assert_eq!(
        decode_receiver_progress_wire_v1(missing.as_bytes()),
        Err(ReceiverProgressWireErrorV1::MissingField)
    );
    let unknown = canonical.replacen(
        r#""receiverComplete":11"#,
        r#""receiverCompleteRenamed":11"#,
        1,
    );
    assert_eq!(
        decode_receiver_progress_wire_v1(unknown.as_bytes()),
        Err(ReceiverProgressWireErrorV1::UnknownField)
    );
}

#[test]
fn receiver_progress_wire_rejects_invalid_syntax_and_size() {
    for invalid in [
        br#"{"type":"receiver_progress"}"#.as_slice(),
        br#"{"type":"receiver_progress","schemaVersion":1,}"#.as_slice(),
        br#"{"type":"receiver_progress","schemaVersion":1,"x":"\u0000"}"#.as_slice(),
        &[0xff][..],
    ] {
        assert!(decode_receiver_progress_wire_v1(invalid).is_err());
    }
    assert_eq!(
        decode_receiver_progress_wire_v1(&vec![b' '; RECEIVER_PROGRESS_WIRE_MAX_BYTES_V1 + 1]),
        Err(ReceiverProgressWireErrorV1::TooLarge)
    );
}

#[test]
fn receiver_progress_wire_encoder_rejects_invalid_values() {
    for invalid in [
        ReceiverProgressWireV1 {
            session_generation: 0,
            ..sample()
        },
        ReceiverProgressWireV1 {
            decoder_generation: 0,
            ..sample()
        },
        ReceiverProgressWireV1 {
            stage_counts: [9_007_199_254_740_992, 0, 0, 0],
            ..sample()
        },
    ] {
        assert_eq!(
            encode_receiver_progress_wire_v1(invalid),
            Err(ReceiverProgressWireErrorV1::InvalidValue)
        );
    }
}
