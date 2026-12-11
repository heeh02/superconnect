//! Qualification of real product exports, not native Session/Record/media execution.
//! Run explicitly with --ignored and both SC_WINDOWS_PRODUCT_PROFILE_EXPORT and
//! SC_MAC_ROOT_PROFILE_EXPORT pointing at the original owner-generated artifacts.
//! No checked-in profile copy or passing fallback exists when exports are absent.

use serde_json::Value;
use superconnect_core::capability::{
    decode_capability_intent_profile_wire_v2, decode_capability_intent_wire_v2,
    encode_capability_intent_profile_wire_v2, encode_capability_intent_wire_v2,
    CapabilityIntentProfileWireMessageV2, CapabilityIntentWireMessageV2, IntentConfigError,
    IntentNegotiationConfig, IntentNegotiationEffect, IntentNegotiationEvent, NegotiationSide,
    ScCapabilityNegotiationV2,
};
use superconnect_core::collaboration_intent::{
    InputPolicy, IntentAxis, IntentCapability, IntentCapabilitySet, IntentResolutionError,
    LocalRole, PeerCapabilityProfile, ProductCapabilityProfile, SessionIntentDraft,
    SinkPresentation, SourceTopology, Topology, TransportPreference,
};
use superconnect_core::SessionGeneration;

fn artifact(variable: &str) -> Vec<u8> {
    let path = std::env::var(variable).unwrap_or_else(|_| panic!("required export: {variable}"));
    std::fs::read(&path).unwrap_or_else(|error| panic!("cannot read {path}: {error}"))
}

fn windows_profile(export: &Value, role: &str, producer: &str) -> ProductCapabilityProfile {
    assert_eq!(export["schemaVersion"], 1);
    assert_eq!(export["platform"], "windows");
    assert_eq!(export["product"], "standard");
    let matches: Vec<_> = export["profiles"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|value| value["role"] == role)
        .collect();
    assert_eq!(matches.len(), 1, "expected one real {role} composition");
    let value = matches[0];
    assert_eq!(value["producer"], producer);
    assert_eq!(value["compositionApiVersion"], 1);
    let mut capabilities = IntentCapabilitySet::EMPTY;
    for (field, axis) in [
        ("localRoleBits", IntentAxis::LocalRole),
        ("sourceTopologyBits", IntentAxis::SourceTopology),
        ("sinkPresentationBits", IntentAxis::SinkPresentation),
        ("inputPolicyBits", IntentAxis::InputPolicy),
        ("transportPreferenceBits", IntentAxis::TransportPreference),
        ("topologyBits", IntentAxis::Topology),
    ] {
        let encoded = value["capabilityIntentProfileV2"][field].as_str().unwrap();
        let raw: u64 = encoded.parse().unwrap();
        assert_eq!(raw.to_string(), encoded, "noncanonical {field}");
        assert_ne!(raw, 0, "empty {field}");
        let bits = IntentCapabilitySet::try_from_bits(raw).unwrap();
        assert_eq!(bits.bits_for_axis(axis), raw, "wrong axis in {field}");
        capabilities = capabilities.union(bits);
    }
    ProductCapabilityProfile::new(capabilities).unwrap()
}

fn canonical_profile(
    profile: ProductCapabilityProfile,
    role: LocalRole,
    generation: SessionGeneration,
) -> PeerCapabilityProfile {
    let message =
        CapabilityIntentProfileWireMessageV2::try_from_product_profile(generation, role, profile)
            .unwrap();
    let wire = encode_capability_intent_profile_wire_v2(message).unwrap();
    let decoded = decode_capability_intent_profile_wire_v2(wire.as_bytes()).unwrap();
    assert_eq!(decoded, message);
    println!("canonical_{role:?}_profile={wire}");
    decoded.peer_profile()
}

fn draft(role: LocalRole, input: InputPolicy) -> SessionIntentDraft {
    SessionIntentDraft::new(
        role,
        SourceTopology::Mirror,
        SinkPresentation::Windowed,
        input,
        TransportPreference::Reliable,
        Topology::Direct,
    )
}

fn config(
    generation: SessionGeneration,
    side: NegotiationSide,
    product: ProductCapabilityProfile,
    peer: PeerCapabilityProfile,
    input: InputPolicy,
) -> Result<IntentNegotiationConfig, IntentConfigError> {
    let (local, remote) = match side {
        NegotiationSide::Offerer => (LocalRole::Source, LocalRole::Sink),
        NegotiationSide::Selector => (LocalRole::Sink, LocalRole::Source),
    };
    IntentNegotiationConfig::new(generation, side, remote, product, peer, draft(local, input))
}

fn wire_event(event: IntentNegotiationEvent) -> IntentNegotiationEvent {
    let value = CapabilityIntentWireMessageV2::try_from_event(event).unwrap();
    let wire = encode_capability_intent_wire_v2(value).unwrap();
    decode_capability_intent_wire_v2(wire.as_bytes())
        .unwrap()
        .try_into_event()
        .unwrap()
}

#[test]
#[ignore = "requires current native product exports; not a native adapter or media test"]
fn windows_source_and_mac_root_exports_negotiate_view_only() {
    let windows: Value =
        serde_json::from_slice(&artifact("SC_WINDOWS_PRODUCT_PROFILE_EXPORT")).unwrap();
    let mac_bytes = artifact("SC_MAC_ROOT_PROFILE_EXPORT");
    let mac = decode_capability_intent_profile_wire_v2(&mac_bytes).unwrap();
    assert_eq!(mac.sender_role(), LocalRole::Sink);
    assert_eq!(
        encode_capability_intent_profile_wire_v2(mac)
            .unwrap()
            .as_bytes(),
        mac_bytes
    );
    let generation = mac.generation();
    let source_product = windows_profile(&windows, "source", "windows_source_product_composition");
    let receiver_product = windows_profile(&windows, "receiver", "windows_product_composition");
    canonical_profile(receiver_product, LocalRole::Sink, generation);
    let source_peer = canonical_profile(source_product, LocalRole::Source, generation);
    let sink_product = ProductCapabilityProfile::new(mac.peer_profile().capabilities()).unwrap();

    // Broad Mac root permission does not authorize a RemoteControl-only local intent
    // against this real ViewOnly Source. This is a Core oracle, not the old Mac binary.
    assert_eq!(
        config(
            generation,
            NegotiationSide::Selector,
            sink_product,
            source_peer,
            InputPolicy::RemoteControl
        ),
        Err(IntentConfigError::Resolution(
            IntentResolutionError::PeerCapabilityMissing(IntentCapability::InputPolicy(
                InputPolicy::RemoteControl
            ))
        ))
    );
    assert_eq!(
        config(
            generation,
            NegotiationSide::Offerer,
            source_product,
            mac.peer_profile(),
            InputPolicy::RemoteControl
        ),
        Err(IntentConfigError::Resolution(
            IntentResolutionError::ProductCapabilityMissing(IntentCapability::InputPolicy(
                InputPolicy::RemoteControl
            ))
        ))
    );

    let mut source = ScCapabilityNegotiationV2::new(
        config(
            generation,
            NegotiationSide::Offerer,
            source_product,
            mac.peer_profile(),
            InputPolicy::ViewOnly,
        )
        .unwrap(),
    );
    let mut sink = ScCapabilityNegotiationV2::new(
        config(
            generation,
            NegotiationSide::Selector,
            sink_product,
            source_peer,
            InputPolicy::ViewOnly,
        )
        .unwrap(),
    );
    let hello = IntentNegotiationEvent::PeerHello {
        generation,
        negotiation_version: Some(2),
    };
    assert!(sink.apply(hello).is_empty());
    let offer = match source.apply(hello).iter().next().copied().unwrap() {
        IntentNegotiationEffect::SendOffer(value) => value,
        other => panic!("expected offer: {other:?}"),
    };
    let selection = match sink
        .apply(wire_event(IntentNegotiationEvent::Offer(offer)))
        .iter()
        .next()
        .copied()
        .unwrap()
    {
        IntentNegotiationEffect::SendSelection(value) => value,
        other => panic!("expected selection: {other:?}"),
    };
    let terminal = source.apply(wire_event(IntentNegotiationEvent::Selection(selection)));
    let commit = terminal
        .iter()
        .find_map(|effect| match effect {
            IntentNegotiationEffect::SendCommit(value) => Some(*value),
            _ => None,
        })
        .expect("expected commit");
    let completed = sink.apply(wire_event(IntentNegotiationEvent::Commit(commit)));
    assert!(completed
        .iter()
        .any(|effect| matches!(effect, IntentNegotiationEffect::Connected(_))));
    for peer in [&source, &sink] {
        assert_eq!(
            peer.binding().unwrap().local_intent.input_policy(),
            InputPolicy::ViewOnly
        );
        assert!(peer.invariants_hold());
    }
}
