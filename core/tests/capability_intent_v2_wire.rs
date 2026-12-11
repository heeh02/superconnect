use serde_json::Value;
use superconnect_core::capability::{
    decode_capability_intent_wire_v2, encode_capability_intent_wire_v2,
    CapabilityIntentWireMessageV2, IntentNegotiationConfig, IntentNegotiationEffect,
    IntentNegotiationEvent, NegotiationSide, ScCapabilityNegotiationV2,
};
use superconnect_core::collaboration_intent::{
    IntentCapability, IntentCapabilitySet, LocalRole, PeerCapabilityProfile,
    ProductCapabilityProfile,
};
use superconnect_core::SessionGeneration;

fn vectors() -> Value {
    serde_json::from_str(include_str!(
        "../../proto/capability-intent-v2-vectors.json"
    ))
    .expect("capability intent v2 vectors must be JSON")
}

#[test]
fn shared_valid_vectors_round_trip_canonically_and_map_to_current_events() {
    for vector in vectors()["validVectors"].as_array().unwrap() {
        let name = vector["name"].as_str().unwrap();
        let canonical = vector["canonicalJson"].as_str().unwrap();
        let expected = &vector["expected"];
        let decoded = decode_capability_intent_wire_v2(canonical.as_bytes())
            .unwrap_or_else(|error| panic!("{name} failed: {error:?}"));
        assert_expected(decoded, expected, name);
        assert_eq!(
            encode_capability_intent_wire_v2(decoded).unwrap(),
            canonical,
            "{name}"
        );
        let event = decoded.try_into_event().unwrap();
        assert_eq!(
            CapabilityIntentWireMessageV2::try_from_event(event).unwrap(),
            decoded,
            "{name}"
        );
    }
}

#[test]
fn shared_invalid_vectors_fail_closed() {
    for vector in vectors()["invalidVectors"].as_array().unwrap() {
        let name = vector["name"].as_str().unwrap();
        let input = vector["json"].as_str().unwrap();
        assert!(
            decode_capability_intent_wire_v2(input.as_bytes()).is_err(),
            "{name}"
        );
    }
}

#[test]
fn coherent_transaction_91_is_accepted_byte_for_byte_by_the_current_reducer() {
    let offer_wire = named("transaction-91-offer");
    let selection_wire = named("transaction-91-selection");
    let commit_wire = named("transaction-91-commit");
    let offer = decode_capability_intent_wire_v2(offer_wire.as_bytes()).unwrap();
    let selection = decode_capability_intent_wire_v2(selection_wire.as_bytes()).unwrap();
    let commit = decode_capability_intent_wire_v2(commit_wire.as_bytes()).unwrap();
    let profile = full_profile();
    let mut offerer = ScCapabilityNegotiationV2::new(
        IntentNegotiationConfig::new(
            SessionGeneration::new(91),
            NegotiationSide::Offerer,
            LocalRole::Sink,
            ProductCapabilityProfile::new(profile).unwrap(),
            PeerCapabilityProfile::new(profile).unwrap(),
            offer.resolved_intent.as_draft(),
        )
        .unwrap(),
    );
    let mut selector = ScCapabilityNegotiationV2::new(
        IntentNegotiationConfig::new(
            SessionGeneration::new(91),
            NegotiationSide::Selector,
            LocalRole::Source,
            ProductCapabilityProfile::new(profile).unwrap(),
            PeerCapabilityProfile::new(profile).unwrap(),
            selection.resolved_intent.as_draft(),
        )
        .unwrap(),
    );
    let hello = IntentNegotiationEvent::PeerHello {
        generation: SessionGeneration::new(91),
        negotiation_version: Some(2),
    };
    assert!(selector.apply(hello).is_empty());
    assert_send_matches(offerer.apply(hello), offer_wire);
    assert_send_matches(
        selector.apply(offer.try_into_event().unwrap()),
        selection_wire,
    );
    let terminal = offerer.apply(selection.try_into_event().unwrap());
    let sent = terminal
        .iter()
        .find_map(|effect| match effect {
            IntentNegotiationEffect::SendCommit(value) => Some(
                CapabilityIntentWireMessageV2::try_from_event(IntentNegotiationEvent::Commit(
                    *value,
                ))
                .unwrap(),
            ),
            _ => None,
        })
        .expect("offerer must send commit");
    assert_eq!(encode_capability_intent_wire_v2(sent).unwrap(), commit_wire);
    assert!(selector
        .apply(commit.try_into_event().unwrap())
        .iter()
        .any(|effect| matches!(effect, IntentNegotiationEffect::Connected(_))));
}

fn assert_expected(value: CapabilityIntentWireMessageV2, expected: &Value, name: &str) {
    assert_eq!(
        value.kind as u8,
        expected["kind"].as_u64().unwrap() as u8,
        "{name}"
    );
    assert_eq!(
        value.generation.get().to_string(),
        expected["generation"].as_str().unwrap(),
        "{name}"
    );
    assert_eq!(
        value.offerer_role as u8,
        expected["offererRole"].as_u64().unwrap() as u8,
        "{name}"
    );
    assert_eq!(
        value.selector_role as u8,
        expected["selectorRole"].as_u64().unwrap() as u8,
        "{name}"
    );
    assert_eq!(
        value.resolved_intent.local_role() as u8,
        expected["localRole"].as_u64().unwrap() as u8,
        "{name}"
    );
    assert_eq!(
        value.resolved_intent.source_topology() as u8,
        expected["sourceTopology"].as_u64().unwrap() as u8,
        "{name}"
    );
    assert_eq!(
        value.resolved_intent.sink_presentation() as u8,
        expected["sinkPresentation"].as_u64().unwrap() as u8,
        "{name}"
    );
    assert_eq!(
        value.resolved_intent.input_policy() as u8,
        expected["inputPolicy"].as_u64().unwrap() as u8,
        "{name}"
    );
    assert_eq!(
        value.resolved_intent.transport_preference() as u8,
        expected["transportPreference"].as_u64().unwrap() as u8,
        "{name}"
    );
    assert_eq!(
        value.resolved_intent.topology() as u8,
        expected["topology"].as_u64().unwrap() as u8,
        "{name}"
    );
}

fn named(name: &str) -> String {
    vectors()["validVectors"]
        .as_array()
        .unwrap()
        .iter()
        .find(|value| value["name"] == name)
        .unwrap()["canonicalJson"]
        .as_str()
        .unwrap()
        .to_owned()
}

fn assert_send_matches(
    effects: superconnect_core::capability::IntentNegotiationEffects,
    expected: String,
) {
    let message = effects
        .iter()
        .find_map(|effect| match effect {
            IntentNegotiationEffect::SendOffer(value) => {
                Some(IntentNegotiationEvent::Offer(*value))
            }
            IntentNegotiationEffect::SendSelection(value) => {
                Some(IntentNegotiationEvent::Selection(*value))
            }
            IntentNegotiationEffect::SendCommit(value) => {
                Some(IntentNegotiationEvent::Commit(*value))
            }
            _ => None,
        })
        .expect("expected outbound message");
    let wire = CapabilityIntentWireMessageV2::try_from_event(message).unwrap();
    assert_eq!(encode_capability_intent_wire_v2(wire).unwrap(), expected);
}

fn full_profile() -> IntentCapabilitySet {
    let mut result = IntentCapabilitySet::EMPTY;
    for role in [LocalRole::Source, LocalRole::Sink, LocalRole::Relay] {
        result = result.with(IntentCapability::LocalRole(role));
    }
    for value in [
        superconnect_core::collaboration_intent::SourceTopology::Extend,
        superconnect_core::collaboration_intent::SourceTopology::Mirror,
        superconnect_core::collaboration_intent::SourceTopology::Primary,
        superconnect_core::collaboration_intent::SourceTopology::Application,
    ] {
        result = result.with(IntentCapability::SourceTopology(value));
    }
    for value in [
        superconnect_core::collaboration_intent::SinkPresentation::Windowed,
        superconnect_core::collaboration_intent::SinkPresentation::Fullscreen,
        superconnect_core::collaboration_intent::SinkPresentation::PictureInPicture,
    ] {
        result = result.with(IntentCapability::SinkPresentation(value));
    }
    for value in [
        superconnect_core::collaboration_intent::InputPolicy::ViewOnly,
        superconnect_core::collaboration_intent::InputPolicy::RemoteControl,
        superconnect_core::collaboration_intent::InputPolicy::RequestControl,
    ] {
        result = result.with(IntentCapability::InputPolicy(value));
    }
    for value in [
        superconnect_core::collaboration_intent::TransportPreference::Reliable,
        superconnect_core::collaboration_intent::TransportPreference::LowestLatency,
        superconnect_core::collaboration_intent::TransportPreference::Automatic,
    ] {
        result = result.with(IntentCapability::TransportPreference(value));
    }
    for value in [
        superconnect_core::collaboration_intent::Topology::Direct,
        superconnect_core::collaboration_intent::Topology::LocalMultiPeer,
        superconnect_core::collaboration_intent::Topology::Relayed,
    ] {
        result = result.with(IntentCapability::Topology(value));
    }
    result
}
