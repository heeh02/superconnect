use serde_json::Value;
use std::collections::BTreeSet;
use superconnect_core::{
    claim_control_envelope_kind_v1, decode_control_envelope_v1, ControlEnvelopeErrorV1,
    SC_CONTROL_ENVELOPE_FIELD_DETAIL_V1 as CONTROL_ENVELOPE_FIELD_DETAIL_V1,
    SC_CONTROL_ENVELOPE_FIELD_GENERATION_V1 as CONTROL_ENVELOPE_FIELD_GENERATION_V1,
    SC_CONTROL_ENVELOPE_FIELD_OPERATION_V1 as CONTROL_ENVELOPE_FIELD_OPERATION_V1,
    SC_CONTROL_ENVELOPE_FIELD_VALUE0_V1 as CONTROL_ENVELOPE_FIELD_VALUE0_V1,
};

#[test]
fn shared_control_envelope_vectors_are_the_portable_routing_authority() {
    let document: Value = serde_json::from_str(include_str!(
        "../../shared/wire/control-envelope-v1-vectors.json"
    ))
    .unwrap();
    let vectors = document["vectors"].as_array().unwrap();
    let manifest: Value =
        serde_json::from_str(include_str!("../../proto/control-envelope-types-v1.json")).unwrap();
    let expected_kinds = manifest["types"]
        .as_array()
        .unwrap()
        .iter()
        .map(|value| value["kind"].as_u64().unwrap() as u32)
        .collect::<BTreeSet<_>>();
    let active_kinds = vectors
        .iter()
        .filter(|value| value["class"] == "active")
        .map(|value| value["kind"].as_u64().unwrap() as u32)
        .collect::<Vec<_>>();
    let malformed_targets = vectors
        .iter()
        .filter_map(|value| value.get("targetKind").and_then(Value::as_u64))
        .map(|value| value as u32)
        .collect::<Vec<_>>();
    assert_eq!(active_kinds.len(), expected_kinds.len());
    assert_eq!(
        active_kinds.iter().copied().collect::<BTreeSet<_>>(),
        expected_kinds
    );
    assert_eq!(malformed_targets.len(), expected_kinds.len());
    assert_eq!(
        malformed_targets.into_iter().collect::<BTreeSet<_>>(),
        expected_kinds
    );
    for vector in vectors {
        let name = vector["name"].as_str().unwrap();
        let bytes = vector["json"].as_str().unwrap().as_bytes();
        match vector["class"].as_str().unwrap() {
            "active" => {
                assert_eq!(
                    claim_control_envelope_kind_v1(bytes),
                    Ok(vector["kind"].as_u64().unwrap() as u32),
                    "{name} claim"
                );
                let event = decode_control_envelope_v1(bytes)
                    .unwrap_or_else(|error| panic!("{name}: {error:?}"));
                assert_eq!(
                    event.kind,
                    vector["kind"].as_u64().unwrap() as u32,
                    "{name}"
                );
                check_u64(
                    vector,
                    name,
                    "generation",
                    CONTROL_ENVELOPE_FIELD_GENERATION_V1,
                    event.presence,
                    event.generation,
                );
                check_u64(
                    vector,
                    name,
                    "operation",
                    CONTROL_ENVELOPE_FIELD_OPERATION_V1,
                    event.presence,
                    event.operation,
                );
                check_u64(
                    vector,
                    name,
                    "value0",
                    CONTROL_ENVELOPE_FIELD_VALUE0_V1,
                    event.presence,
                    event.value0,
                );
                if let Some(detail) = vector.get("detail") {
                    assert_ne!(
                        event.presence & CONTROL_ENVELOPE_FIELD_DETAIL_V1,
                        0,
                        "{name}"
                    );
                    assert_eq!(event.detail, detail.as_u64().unwrap() as u32, "{name}");
                }
            }
            "malformed" => {
                assert_eq!(
                    decode_control_envelope_v1(bytes),
                    Err(ControlEnvelopeErrorV1::Malformed),
                    "{name}"
                );
                if let Some(target) = vector.get("targetKind").and_then(Value::as_u64) {
                    assert_eq!(
                        claim_control_envelope_kind_v1(bytes),
                        Ok(target as u32),
                        "{name}"
                    );
                }
            }
            "unknown" => {
                assert_eq!(
                    decode_control_envelope_v1(bytes),
                    Err(ControlEnvelopeErrorV1::Unknown),
                    "{name}"
                );
                assert_eq!(
                    claim_control_envelope_kind_v1(bytes),
                    Err(ControlEnvelopeErrorV1::Unknown),
                    "{name}"
                );
            }
            "legacy" => {
                assert_eq!(
                    decode_control_envelope_v1(bytes),
                    Err(ControlEnvelopeErrorV1::Legacy),
                    "{name}"
                );
                assert_eq!(
                    claim_control_envelope_kind_v1(bytes),
                    Err(ControlEnvelopeErrorV1::Legacy),
                    "{name}"
                );
            }
            other => panic!("{name}: unsupported class {other}"),
        }
    }
    assert_eq!(vectors.len(), 53);
}

#[test]
fn typed_auxiliary_encoders_are_canonical_and_reclassify_exactly() {
    use superconnect_core::*;
    let caps = ControlCapsUpdateV1 {
        codecs: 3,
        screen_width: 1920,
        screen_height: 2880,
        scale: Some(2.0),
        refresh_rate: Some(120),
        refresh_rate_max: None,
        pen: Some(true),
        hdr_hlg: None,
        hdr_pq: None,
    };
    let caps_wire = encode_control_caps_update_v1(caps).unwrap();
    assert_eq!(
        decode_control_caps_update_v1(caps_wire.as_bytes()),
        Ok(caps)
    );
    assert_eq!(
        decode_control_envelope_v1(caps_wire.as_bytes())
            .unwrap()
            .kind,
        SC_CONTROL_KIND_CAPS_UPDATE_V1
    );

    let text = "你好 \"Rust\"";
    let text_wire = encode_control_text_wire_v1(text).unwrap();
    assert_eq!(
        decode_control_text_wire_v1(text_wire.as_bytes()).unwrap(),
        text
    );
    assert!(encode_control_text_wire_v1("\0").is_err());

    assert_eq!(
        encode_control_error_wire_v1(SC_CONTROL_ERROR_REASON_VERSION_MISMATCH_V1).unwrap(),
        "{\"type\":\"error\",\"code\":\"version_mismatch\",\"message\":\"version_mismatch\"}"
    );
    assert_eq!(
        encode_control_error_wire_v1(SC_CONTROL_ERROR_REASON_AUTH_REQUIRED_V1).unwrap(),
        "{\"type\":\"error\",\"reason\":\"auth_required\",\"message\":\"auth_required\"}"
    );
    assert_eq!(
        encode_control_error_wire_v1(SC_CONTROL_ERROR_REASON_SESSION_CAPACITY_V1).unwrap(),
        "{\"type\":\"error\",\"reason\":\"session_capacity\",\"message\":\"session_busy\"}"
    );
    assert_eq!(
        encode_control_udp_aux_wire_v1(SC_CONTROL_KIND_UDP_UNAVAILABLE_V1, 0).unwrap(),
        "{\"type\":\"udp_unavailable\"}"
    );
    assert_eq!(
        encode_control_video_epoch_wire_v1(7, 9),
        "{\"type\":\"video_epoch\",\"videoEpoch\":7,\"firstFrameSeq\":9}"
    );
    let anchor = encode_control_aux_anchor_accepted_wire_v1(1_u64 << 32 | 2, 3).unwrap();
    let event = decode_control_envelope_v1(anchor.as_bytes()).unwrap();
    assert_eq!(
        (event.kind, event.generation, event.value0),
        (SC_CONTROL_KIND_ANCHOR_ACCEPTED_V1, 1_u64 << 32 | 2, 3)
    );
}

#[test]
fn every_session_fatal_reason_has_one_portable_error_wire_or_no_transport_wire() {
    use superconnect_core::session::SessionFatalReason;
    use superconnect_core::*;
    let cases = [
        (
            SessionFatalReason::AuthenticationRequired,
            Some("auth_required"),
        ),
        (
            SessionFatalReason::AuthenticationFailed,
            Some("auth_failed"),
        ),
        (
            SessionFatalReason::UnexpectedReenrollment,
            Some("auth_failed"),
        ),
        (
            SessionFatalReason::CredentialUnavailable,
            Some("credential_unavailable"),
        ),
        (
            SessionFatalReason::CapabilityCommitFailed,
            Some("capability_failed"),
        ),
        (SessionFatalReason::AdmissionRejected, Some("session_busy")),
        (SessionFatalReason::HandshakeTimedOut, Some("auth_timeout")),
        (
            SessionFatalReason::IdentifierSpaceExhausted,
            Some("protocol_error"),
        ),
        (SessionFatalReason::TransportFailed, None),
        (SessionFatalReason::FinalAckFailed, Some("ack_failed")),
        (
            SessionFatalReason::PairingRejected,
            Some("pairing_rejected"),
        ),
    ];
    for (reason, expected) in cases {
        let encoded = encode_control_session_fatal_error_wire_v1(reason);
        match expected {
            Some(expected) => {
                let wire = encoded.unwrap();
                let event = decode_control_envelope_v1(wire.as_bytes()).unwrap();
                assert_eq!(event.kind, SC_CONTROL_KIND_ERROR_V1);
                assert!(wire.contains(expected), "{reason:?}: {wire}");
            }
            None => assert_eq!(encoded, Err(ControlEnvelopeErrorV1::Malformed)),
        }
    }
}

fn check_u64(vector: &Value, name: &str, field: &str, bit: u32, presence: u32, actual: u64) {
    if let Some(expected) = vector.get(field) {
        assert_ne!(presence & bit, 0, "{name} missing {field}");
        assert_eq!(
            actual,
            expected.as_str().unwrap().parse::<u64>().unwrap(),
            "{name} {field}"
        );
    } else {
        assert_eq!(presence & bit, 0, "{name} unexpectedly has {field}");
        assert_eq!(actual, 0, "{name} nonzero absent {field}");
    }
}

#[test]
fn payload_size_and_invalid_utf8_fail_without_classification() {
    assert_eq!(
        decode_control_envelope_v1(&vec![b' '; 65_537]),
        Err(ControlEnvelopeErrorV1::TooLarge)
    );
    assert_eq!(
        decode_control_envelope_v1(&[
            b'{', b'"', b't', b'y', b'p', b'e', b'"', b':', b'"', 0xff, b'"', b'}'
        ]),
        Err(ControlEnvelopeErrorV1::Malformed)
    );
}

#[test]
fn error_fields_and_hdr_presence_are_canonical() {
    let malformed = [
        // A typed selector may carry only its absent or canonical message projection.
        r#"{"type":"error","reason":"auth_failed","message":"auth_required"}"#,
        r#"{"type":"error","reason":"auth_failed","message":""}"#,
        r#"{"type":"error","reason":"auth_failed","message":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}"#,
        r#"{"type":"error","code":"version_mismatch","message":"auth_failed"}"#,
        // Every present candidate field is bounded, including unselected fields and unknown reasons.
        r#"{"type":"error","reason":"future_reason","message":""}"#,
        r#"{"type":"error","reason":"future_reason","message":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}"#,
        // An HDR object must select at least one typed field.
        r#"{"type":"caps_update","caps":{"codecs":["h264"],"screenWidth":1920,"screenHeight":1080,"hdr":{}}}"#,
    ];
    for wire in malformed {
        assert_eq!(
            decode_control_envelope_v1(wire.as_bytes()),
            Err(ControlEnvelopeErrorV1::Malformed),
            "{wire}"
        );
    }

    let valid = [
        r#"{"type":"error","reason":"auth_failed"}"#,
        r#"{"type":"error","reason":"auth_failed","message":"auth_failed"}"#,
        r#"{"type":"error","reason":"session_capacity","message":"session_busy"}"#,
        r#"{"type":"error","code":"version_mismatch","message":"version_mismatch"}"#,
        r#"{"type":"error","message":"session_busy"}"#,
        r#"{"type":"caps_update","caps":{"codecs":["h264"],"screenWidth":1920,"screenHeight":1080,"hdr":{"hlg":false}}}"#,
    ];
    for wire in valid {
        decode_control_envelope_v1(wire.as_bytes()).unwrap_or_else(|error| {
            panic!("{wire}: {error:?}");
        });
    }
    let capacity = decode_control_envelope_v1(
        br#"{"type":"error","reason":"session_capacity","message":"session_busy"}"#,
    )
    .unwrap();
    assert_eq!(
        capacity.detail,
        superconnect_core::SC_CONTROL_ERROR_REASON_SESSION_CAPACITY_V1
    );
}
