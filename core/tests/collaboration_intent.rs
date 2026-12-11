use superconnect_core::capability::{CapabilitySet, MediaRole, ProjectionIntent, TransportKind};
use superconnect_core::collaboration_intent::{
    resolve_intent, InputPolicy, IntentAxis, IntentCapability, IntentCapabilityBitsError,
    IntentCapabilitySet, IntentCombinationError, IntentParseError, IntentResolutionError,
    LegacyCapabilityBridgeError, LegacyIntentBridgeError, LocalRole, PeerCapabilityProfile,
    ProductCapabilityProfile, ProfileError, ResolvedIntent, SessionIntentDraft, SinkPresentation,
    SourceTopology, Topology, TransportPreference, SESSION_INTENT_FIELD_COUNT,
};

fn all_capabilities() -> IntentCapabilitySet {
    let mut capabilities = IntentCapabilitySet::EMPTY;
    for value in [LocalRole::Source, LocalRole::Sink, LocalRole::Relay] {
        capabilities = capabilities.with(IntentCapability::LocalRole(value));
    }
    for value in [
        SourceTopology::Extend,
        SourceTopology::Mirror,
        SourceTopology::Primary,
        SourceTopology::Application,
    ] {
        capabilities = capabilities.with(IntentCapability::SourceTopology(value));
    }
    for value in [
        SinkPresentation::Windowed,
        SinkPresentation::Fullscreen,
        SinkPresentation::PictureInPicture,
    ] {
        capabilities = capabilities.with(IntentCapability::SinkPresentation(value));
    }
    for value in [
        InputPolicy::ViewOnly,
        InputPolicy::RemoteControl,
        InputPolicy::RequestControl,
    ] {
        capabilities = capabilities.with(IntentCapability::InputPolicy(value));
    }
    for value in [
        TransportPreference::Reliable,
        TransportPreference::LowestLatency,
        TransportPreference::Automatic,
    ] {
        capabilities = capabilities.with(IntentCapability::TransportPreference(value));
    }
    for value in [
        Topology::Direct,
        Topology::LocalMultiPeer,
        Topology::Relayed,
    ] {
        capabilities = capabilities.with(IntentCapability::Topology(value));
    }
    capabilities
}

fn full_profiles() -> (ProductCapabilityProfile, PeerCapabilityProfile) {
    let capabilities = all_capabilities();
    (
        ProductCapabilityProfile::new(capabilities).unwrap(),
        PeerCapabilityProfile::new(capabilities).unwrap(),
    )
}

fn capabilities_with_transports(values: &[TransportPreference]) -> IntentCapabilitySet {
    let mut capabilities = all_capabilities().without_axis(IntentAxis::TransportPreference);
    for value in values {
        capabilities = capabilities.with(IntentCapability::TransportPreference(*value));
    }
    capabilities
}

fn draft() -> SessionIntentDraft {
    SessionIntentDraft::new(
        LocalRole::Source,
        SourceTopology::Extend,
        SinkPresentation::Windowed,
        InputPolicy::RemoteControl,
        TransportPreference::Reliable,
        Topology::Direct,
    )
}

#[test]
fn axes_and_domain_values_have_stable_fixed_width_ids() {
    assert_eq!(SESSION_INTENT_FIELD_COUNT, 6);
    assert_eq!(std::mem::size_of::<LocalRole>(), 1);
    assert_eq!(std::mem::size_of::<SourceTopology>(), 1);
    assert_eq!(std::mem::size_of::<SinkPresentation>(), 1);
    assert_eq!(std::mem::size_of::<InputPolicy>(), 1);
    assert_eq!(std::mem::size_of::<TransportPreference>(), 1);
    assert_eq!(std::mem::size_of::<Topology>(), 1);
    assert_eq!(std::mem::size_of::<SessionIntentDraft>(), 6);
    assert_eq!(std::mem::size_of::<ResolvedIntent>(), 6);
    assert_eq!(std::mem::size_of::<IntentCapabilitySet>(), 8);
    assert_eq!(std::mem::size_of::<ProductCapabilityProfile>(), 8);
    assert_eq!(std::mem::size_of::<PeerCapabilityProfile>(), 8);

    assert_eq!(LocalRole::Source as u8, 1);
    assert_eq!(LocalRole::Sink as u8, 2);
    assert_eq!(LocalRole::Relay as u8, 3);
    assert_eq!(SourceTopology::Application as u8, 4);
    assert_eq!(SinkPresentation::PictureInPicture as u8, 3);
    assert_eq!(InputPolicy::RequestControl as u8, 3);
    assert_eq!(TransportPreference::Automatic as u8, 3);
    assert_eq!(Topology::Relayed as u8, 3);
}

#[test]
fn fixed_numeric_parser_accepts_every_known_axis_and_rejects_future_values() {
    let parsed = SessionIntentDraft::parse([3, 4, 3, 3, 3, 3]).unwrap();
    assert_eq!(parsed.local_role(), LocalRole::Relay);
    assert_eq!(parsed.source_topology(), SourceTopology::Application);
    assert_eq!(
        parsed.sink_presentation(),
        SinkPresentation::PictureInPicture
    );
    assert_eq!(parsed.input_policy(), InputPolicy::RequestControl);
    assert_eq!(
        parsed.transport_preference(),
        TransportPreference::Automatic
    );
    assert_eq!(parsed.topology(), Topology::Relayed);

    for (index, axis) in [
        IntentAxis::LocalRole,
        IntentAxis::SourceTopology,
        IntentAxis::SinkPresentation,
        IntentAxis::InputPolicy,
        IntentAxis::TransportPreference,
        IntentAxis::Topology,
    ]
    .into_iter()
    .enumerate()
    {
        let mut raw = [1_u8; SESSION_INTENT_FIELD_COUNT];
        raw[index] = 0xff;
        assert_eq!(
            SessionIntentDraft::parse(raw),
            Err(IntentParseError::UnknownValue { axis, value: 0xff })
        );
    }
}

#[test]
fn legacy_v1_default_matches_frozen_pre_negotiation_source_contract() {
    let product = ProductCapabilityProfile::legacy_v1();
    let peer = PeerCapabilityProfile::legacy_v1();
    let resolved = resolve_intent(product, peer, SessionIntentDraft::legacy_v1()).unwrap();

    assert_eq!(resolved.local_role(), LocalRole::Source);
    assert_eq!(resolved.source_topology(), SourceTopology::Extend);
    assert_eq!(resolved.sink_presentation(), SinkPresentation::Windowed);
    assert_eq!(resolved.input_policy(), InputPolicy::RemoteControl);
    assert_eq!(
        resolved.transport_preference(),
        TransportPreference::Reliable
    );
    assert_eq!(resolved.topology(), Topology::Direct);
}

#[test]
fn existing_capability_meanings_have_explicit_non_lossy_bridges() {
    assert_eq!(LocalRole::from(MediaRole::Host), LocalRole::Source);
    assert_eq!(LocalRole::from(MediaRole::Receiver), LocalRole::Sink);
    assert_eq!(MediaRole::try_from(LocalRole::Source), Ok(MediaRole::Host));
    assert_eq!(
        MediaRole::try_from(LocalRole::Sink),
        Ok(MediaRole::Receiver)
    );
    assert_eq!(
        MediaRole::try_from(LocalRole::Relay),
        Err(LegacyIntentBridgeError::UnsupportedLocalRole(
            LocalRole::Relay
        ))
    );
    assert_eq!(
        SourceTopology::from(ProjectionIntent::Mirror),
        SourceTopology::Mirror
    );
    assert_eq!(
        ProjectionIntent::try_from(SourceTopology::Application),
        Err(LegacyIntentBridgeError::UnsupportedSourceTopology(
            SourceTopology::Application
        ))
    );
    assert_eq!(
        TransportPreference::from(TransportKind::Tcp),
        TransportPreference::Reliable
    );
    assert_eq!(
        TransportKind::try_from(TransportPreference::Automatic),
        Err(LegacyIntentBridgeError::UnsupportedTransportPreference(
            TransportPreference::Automatic
        ))
    );

    let legacy = CapabilitySet::EMPTY
        .with_role(MediaRole::Host)
        .with_projection(ProjectionIntent::Extend)
        .with_transport(TransportKind::Tcp);
    let bridged = IntentCapabilitySet::from_capability_v1(
        legacy,
        SinkPresentation::Windowed,
        InputPolicy::RemoteControl,
        Topology::Direct,
    )
    .unwrap();
    for required in [
        IntentCapability::LocalRole(LocalRole::Source),
        IntentCapability::SourceTopology(SourceTopology::Extend),
        IntentCapability::SinkPresentation(SinkPresentation::Windowed),
        IntentCapability::InputPolicy(InputPolicy::RemoteControl),
        IntentCapability::TransportPreference(TransportPreference::Reliable),
        IntentCapability::Topology(Topology::Direct),
    ] {
        assert!(bridged.contains(required));
    }
}

#[test]
fn profile_and_legacy_parsers_reject_unknown_future_bits() {
    let unknown = 1_u64 << 63;
    assert_eq!(
        IntentCapabilitySet::try_from_bits(unknown),
        Err(IntentCapabilityBitsError::UnknownBits { bits: unknown })
    );
    let known = all_capabilities();
    assert_eq!(IntentCapabilitySet::try_from_bits(known.bits()), Ok(known));
    for bit_index in 0..64 {
        let bit = 1_u64 << bit_index;
        if known.bits() & bit == 0 {
            assert_eq!(
                IntentCapabilitySet::try_from_bits(bit),
                Err(IntentCapabilityBitsError::UnknownBits { bits: bit })
            );
        }
    }
    let legacy = CapabilitySet::from_bits(unknown);
    assert_eq!(
        IntentCapabilitySet::from_capability_v1(
            legacy,
            SinkPresentation::Windowed,
            InputPolicy::RemoteControl,
            Topology::Direct,
        ),
        Err(LegacyCapabilityBridgeError::UnknownBits { bits: unknown })
    );
}

#[test]
fn automatic_transport_resolves_to_the_fastest_common_concrete_transport() {
    let product = ProductCapabilityProfile::new(capabilities_with_transports(&[
        TransportPreference::Reliable,
        TransportPreference::LowestLatency,
    ]))
    .unwrap();
    let automatic = SessionIntentDraft::new(
        LocalRole::Source,
        SourceTopology::Extend,
        SinkPresentation::Windowed,
        InputPolicy::ViewOnly,
        TransportPreference::Automatic,
        Topology::Direct,
    );

    let lowest_latency_peer = PeerCapabilityProfile::new(capabilities_with_transports(&[
        TransportPreference::Reliable,
        TransportPreference::LowestLatency,
    ]))
    .unwrap();
    assert_eq!(
        resolve_intent(product, lowest_latency_peer, automatic)
            .unwrap()
            .transport_preference(),
        TransportPreference::LowestLatency
    );

    let reliable_peer = PeerCapabilityProfile::new(capabilities_with_transports(&[
        TransportPreference::Reliable,
    ]))
    .unwrap();
    assert_eq!(
        resolve_intent(product, reliable_peer, automatic)
            .unwrap()
            .transport_preference(),
        TransportPreference::Reliable
    );

    let lowest_latency_only = ProductCapabilityProfile::new(capabilities_with_transports(&[
        TransportPreference::LowestLatency,
    ]))
    .unwrap();
    assert_eq!(
        resolve_intent(lowest_latency_only, reliable_peer, automatic),
        Err(IntentResolutionError::InvalidCombination(
            IntentCombinationError::NoCommonTransport
        ))
    );
}

#[test]
fn profiles_require_at_least_one_capability_on_every_axis() {
    assert_eq!(
        ProductCapabilityProfile::new(IntentCapabilitySet::EMPTY),
        Err(ProfileError::MissingAxis(IntentAxis::LocalRole))
    );
    let complete = all_capabilities();
    for capability in [
        IntentCapability::LocalRole(LocalRole::Source),
        IntentCapability::SourceTopology(SourceTopology::Extend),
        IntentCapability::SinkPresentation(SinkPresentation::Windowed),
        IntentCapability::InputPolicy(InputPolicy::ViewOnly),
        IntentCapability::TransportPreference(TransportPreference::Reliable),
        IntentCapability::Topology(Topology::Direct),
    ] {
        let only = IntentCapabilitySet::EMPTY.with(capability);
        assert!(ProductCapabilityProfile::new(
            complete.without_axis(capability.axis()).union(only)
        )
        .is_ok());
    }
}

#[test]
fn resolver_fails_closed_for_product_then_peer_capability() {
    let selected = draft();
    let product_missing =
        all_capabilities().without(IntentCapability::InputPolicy(InputPolicy::RemoteControl));
    let peer_missing = all_capabilities().without(IntentCapability::Topology(Topology::Direct));

    assert_eq!(
        resolve_intent(
            ProductCapabilityProfile::new(product_missing).unwrap(),
            PeerCapabilityProfile::new(all_capabilities()).unwrap(),
            selected,
        ),
        Err(IntentResolutionError::ProductCapabilityMissing(
            IntentCapability::InputPolicy(InputPolicy::RemoteControl)
        ))
    );
    assert_eq!(
        resolve_intent(
            ProductCapabilityProfile::new(all_capabilities()).unwrap(),
            PeerCapabilityProfile::new(peer_missing).unwrap(),
            selected,
        ),
        Err(IntentResolutionError::PeerCapabilityMissing(
            IntentCapability::Topology(Topology::Direct)
        ))
    );

    let peer_without_sink =
        all_capabilities().without(IntentCapability::LocalRole(LocalRole::Sink));
    assert_eq!(
        resolve_intent(
            ProductCapabilityProfile::new(all_capabilities()).unwrap(),
            PeerCapabilityProfile::new(peer_without_sink).unwrap(),
            selected,
        ),
        Err(IntentResolutionError::PeerCapabilityMissing(
            IntentCapability::LocalRole(LocalRole::Sink)
        ))
    );
}

#[test]
fn six_axes_remain_orthogonal_except_for_the_explicit_relay_invariant() {
    let (product, peer) = full_profiles();
    let base = draft();
    let variants = [
        SessionIntentDraft::new(
            LocalRole::Sink,
            base.source_topology(),
            base.sink_presentation(),
            base.input_policy(),
            base.transport_preference(),
            base.topology(),
        ),
        SessionIntentDraft::new(
            base.local_role(),
            SourceTopology::Application,
            base.sink_presentation(),
            base.input_policy(),
            base.transport_preference(),
            base.topology(),
        ),
        SessionIntentDraft::new(
            base.local_role(),
            base.source_topology(),
            SinkPresentation::PictureInPicture,
            base.input_policy(),
            base.transport_preference(),
            base.topology(),
        ),
        SessionIntentDraft::new(
            base.local_role(),
            base.source_topology(),
            base.sink_presentation(),
            InputPolicy::RequestControl,
            base.transport_preference(),
            base.topology(),
        ),
        SessionIntentDraft::new(
            base.local_role(),
            base.source_topology(),
            base.sink_presentation(),
            base.input_policy(),
            TransportPreference::LowestLatency,
            base.topology(),
        ),
        SessionIntentDraft::new(
            base.local_role(),
            base.source_topology(),
            base.sink_presentation(),
            base.input_policy(),
            base.transport_preference(),
            Topology::LocalMultiPeer,
        ),
    ];
    for variant in variants {
        let resolved = resolve_intent(product, peer, variant).unwrap();
        assert_eq!(resolved.as_draft(), variant);
    }

    let invalid = SessionIntentDraft::new(
        LocalRole::Relay,
        SourceTopology::Extend,
        SinkPresentation::Windowed,
        InputPolicy::ViewOnly,
        TransportPreference::Reliable,
        Topology::Direct,
    );
    assert_eq!(
        resolve_intent(product, peer, invalid),
        Err(IntentResolutionError::InvalidCombination(
            IntentCombinationError::RelayRequiresRelayedTopology
        ))
    );

    let relay = SessionIntentDraft::new(
        LocalRole::Relay,
        SourceTopology::Extend,
        SinkPresentation::Windowed,
        InputPolicy::ViewOnly,
        TransportPreference::Reliable,
        Topology::Relayed,
    );
    let endpoint_peer = all_capabilities()
        .without_axis(IntentAxis::LocalRole)
        .with(IntentCapability::LocalRole(LocalRole::Source));
    assert_eq!(
        resolve_intent(
            product,
            PeerCapabilityProfile::new(endpoint_peer).unwrap(),
            relay,
        )
        .unwrap()
        .as_draft(),
        relay
    );
}

#[test]
fn every_authorized_combination_resolves_deterministically() {
    let (product, peer) = full_profiles();
    let mut resolved_count = 0;
    for role in [LocalRole::Source, LocalRole::Sink, LocalRole::Relay] {
        for source in [
            SourceTopology::Extend,
            SourceTopology::Mirror,
            SourceTopology::Primary,
            SourceTopology::Application,
        ] {
            for presentation in [
                SinkPresentation::Windowed,
                SinkPresentation::Fullscreen,
                SinkPresentation::PictureInPicture,
            ] {
                for input in [
                    InputPolicy::ViewOnly,
                    InputPolicy::RemoteControl,
                    InputPolicy::RequestControl,
                ] {
                    for transport in [
                        TransportPreference::Reliable,
                        TransportPreference::LowestLatency,
                        TransportPreference::Automatic,
                    ] {
                        for topology in [
                            Topology::Direct,
                            Topology::LocalMultiPeer,
                            Topology::Relayed,
                        ] {
                            let candidate = SessionIntentDraft::new(
                                role,
                                source,
                                presentation,
                                input,
                                transport,
                                topology,
                            );
                            let result = resolve_intent(product, peer, candidate);
                            if role == LocalRole::Relay && topology != Topology::Relayed {
                                assert!(matches!(
                                    result,
                                    Err(IntentResolutionError::InvalidCombination(_))
                                ));
                            } else {
                                let expected_transport =
                                    if transport == TransportPreference::Automatic {
                                        TransportPreference::LowestLatency
                                    } else {
                                        transport
                                    };
                                assert_eq!(
                                    result.unwrap().as_draft(),
                                    SessionIntentDraft::new(
                                        role,
                                        source,
                                        presentation,
                                        input,
                                        expected_transport,
                                        topology,
                                    )
                                );
                                resolved_count += 1;
                            }
                        }
                    }
                }
            }
        }
    }
    assert_eq!(resolved_count, 756);
}

#[test]
fn randomized_raw_inputs_never_bypass_parser_profiles_or_combination_rules() {
    let (product, peer) = full_profiles();
    let mut seed = 0x6a09_e667_f3bc_c909_u64;
    for _ in 0..100_000 {
        seed ^= seed << 7;
        seed ^= seed >> 9;
        seed ^= seed << 8;
        let raw = seed.to_le_bytes();
        let fields = [raw[0], raw[1], raw[2], raw[3], raw[4], raw[5]];
        if let Ok(parsed) = SessionIntentDraft::parse(fields) {
            match resolve_intent(product, peer, parsed) {
                Ok(resolved) => {
                    assert_eq!(resolved.as_draft(), parsed);
                    assert!(
                        parsed.local_role() != LocalRole::Relay
                            || parsed.topology() == Topology::Relayed
                    );
                }
                Err(IntentResolutionError::InvalidCombination(
                    IntentCombinationError::RelayRequiresRelayedTopology,
                )) => {
                    assert_eq!(parsed.local_role(), LocalRole::Relay);
                    assert_ne!(parsed.topology(), Topology::Relayed);
                }
                other => panic!("fully authorized profiles produced unexpected result: {other:?}"),
            }
        }
    }
}
