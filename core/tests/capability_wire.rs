use superconnect_core::capability::{
    decode_capability_wire_v1, encode_capability_wire_v1, CapabilityId, CapabilitySet,
    CapabilityWireErrorV1, CapabilityWireKindV1, CapabilityWireMessageV1, MediaRole,
    ProjectionIntent, TransportKind, NEGOTIATION_VERSION_1,
};
use superconnect_core::SessionGeneration;

fn offer() -> CapabilityWireMessageV1 {
    CapabilityWireMessageV1 {
        kind: CapabilityWireKindV1::Offer,
        generation: SessionGeneration::new(u64::MAX),
        negotiation_version: NEGOTIATION_VERSION_1,
        capabilities: CapabilitySet::EMPTY
            .with(CapabilityId::MediaHost)
            .with(CapabilityId::ProjectionMirror)
            .with(CapabilityId::TransportTcp),
        offerer_role: MediaRole::Host,
        selector_role: MediaRole::Receiver,
        projection: ProjectionIntent::Mirror,
        transport: TransportKind::Tcp,
    }
}

#[test]
fn capability_wire_round_trips_full_u64_and_exact_json() {
    let value = offer();
    let encoded = encode_capability_wire_v1(value).unwrap();
    assert_eq!(
        encoded,
        concat!(
            "{\"type\":\"capability\",\"capabilityEnvelope\":{\"kind\":\"offer\",",
            "\"generation\":\"18446744073709551615\",\"version\":1,",
            "\"capabilities\":\"66049\",\"offererRole\":\"host\",",
            "\"selectorRole\":\"receiver\",\"projection\":\"mirror\",",
            "\"transport\":\"tcp\"}}"
        )
    );
    assert_eq!(decode_capability_wire_v1(encoded.as_bytes()), Ok(value));
}

#[test]
fn capability_wire_supports_selection_and_commit() {
    for kind in [
        CapabilityWireKindV1::Selection,
        CapabilityWireKindV1::Commit,
    ] {
        let value = CapabilityWireMessageV1 {
            kind,
            capabilities: CapabilitySet::EMPTY,
            ..offer()
        };
        assert_eq!(
            decode_capability_wire_v1(encode_capability_wire_v1(value).unwrap().as_bytes()),
            Ok(value)
        );
    }
}

#[test]
fn capability_wire_rejects_noncanonical_and_invalid_values() {
    let valid = encode_capability_wire_v1(offer()).unwrap();
    for invalid in [
        valid.replace(
            "\"generation\":\"18446744073709551615\"",
            "\"generation\":\"01\"",
        ),
        valid.replace("\"version\":1", "\"version\":2"),
        valid.replace("\"transport\":\"tcp\"", "\"transport\":\"udp\""),
        valid.replace("\"selectorRole\":\"receiver\"", "\"selectorRole\":\"host\""),
        valid.replace("\"projection\":\"mirror\"", "\"projection\":\"unknown\""),
        valid.replace(
            "\"capabilities\":\"66049\"",
            "\"capabilities\":\"18446744073709551615\"",
        ),
        valid.replace("\"transport\":\"tcp\"", "\"extra\":1,\"transport\":\"tcp\""),
        valid.replace(
            "\"kind\":\"offer\"",
            "\"kind\":\"offer\",\"kind\":\"offer\"",
        ),
    ] {
        assert!(
            decode_capability_wire_v1(invalid.as_bytes()).is_err(),
            "{invalid}"
        );
    }
    let selection = CapabilityWireMessageV1 {
        kind: CapabilityWireKindV1::Selection,
        ..offer()
    };
    assert_eq!(
        encode_capability_wire_v1(selection),
        Err(CapabilityWireErrorV1::InvariantViolation)
    );
}
