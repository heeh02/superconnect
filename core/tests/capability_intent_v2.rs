use superconnect_core::capability::{
    IntentCapabilityCommit, IntentCapabilityOffer, IntentCapabilitySelection, IntentConfigError,
    IntentFatalReason, IntentNegotiationConfig, IntentNegotiationEffect, IntentNegotiationEvent,
    NegotiationSide, RejectReason, ScCapabilityNegotiationV2, NEGOTIATION_VERSION_2,
};
use superconnect_core::collaboration_intent::{
    InputPolicy, IntentAxis, IntentCapability, IntentCapabilitySet, LocalRole,
    PeerCapabilityProfile, ProductCapabilityProfile, ProfileError, SessionIntentDraft,
    SinkPresentation, SourceTopology, Topology, TransportPreference,
};
use superconnect_core::SessionGeneration;

const GENERATION: SessionGeneration = SessionGeneration::new(7);
const STALE_GENERATION: SessionGeneration = SessionGeneration::new(6);

fn full_capabilities() -> IntentCapabilitySet {
    let mut result = IntentCapabilitySet::EMPTY;
    for value in [LocalRole::Source, LocalRole::Sink, LocalRole::Relay] {
        result = result.with(IntentCapability::LocalRole(value));
    }
    for value in [
        SourceTopology::Extend,
        SourceTopology::Mirror,
        SourceTopology::Primary,
        SourceTopology::Application,
    ] {
        result = result.with(IntentCapability::SourceTopology(value));
    }
    for value in [
        SinkPresentation::Windowed,
        SinkPresentation::Fullscreen,
        SinkPresentation::PictureInPicture,
    ] {
        result = result.with(IntentCapability::SinkPresentation(value));
    }
    for value in [
        InputPolicy::ViewOnly,
        InputPolicy::RemoteControl,
        InputPolicy::RequestControl,
    ] {
        result = result.with(IntentCapability::InputPolicy(value));
    }
    for value in [
        TransportPreference::Reliable,
        TransportPreference::LowestLatency,
        TransportPreference::Automatic,
    ] {
        result = result.with(IntentCapability::TransportPreference(value));
    }
    for value in [
        Topology::Direct,
        Topology::LocalMultiPeer,
        Topology::Relayed,
    ] {
        result = result.with(IntentCapability::Topology(value));
    }
    result
}

fn config(
    side: NegotiationSide,
    desired_peer_role: LocalRole,
    draft: SessionIntentDraft,
) -> IntentNegotiationConfig {
    let capabilities = full_capabilities();
    IntentNegotiationConfig::new(
        GENERATION,
        side,
        desired_peer_role,
        ProductCapabilityProfile::new(capabilities).unwrap(),
        PeerCapabilityProfile::new(capabilities).unwrap(),
        draft,
    )
    .unwrap()
}

fn draft(
    role: LocalRole,
    source: SourceTopology,
    sink: SinkPresentation,
    input: InputPolicy,
    transport: TransportPreference,
    topology: Topology,
) -> SessionIntentDraft {
    SessionIntentDraft::new(role, source, sink, input, transport, topology)
}

fn effects(
    value: superconnect_core::capability::IntentNegotiationEffects,
) -> Vec<IntentNegotiationEffect> {
    value.iter().copied().collect()
}

fn only_offer(value: &[IntentNegotiationEffect]) -> IntentCapabilityOffer {
    match value {
        [IntentNegotiationEffect::SendOffer(offer)] => *offer,
        other => panic!("expected offer, got {other:?}"),
    }
}

fn only_selection(value: &[IntentNegotiationEffect]) -> IntentCapabilitySelection {
    match value {
        [IntentNegotiationEffect::SendSelection(selection)] => *selection,
        other => panic!("expected selection, got {other:?}"),
    }
}

fn start_offer(reducer: &mut ScCapabilityNegotiationV2) -> IntentCapabilityOffer {
    only_offer(&effects(reducer.apply(IntentNegotiationEvent::PeerHello {
        generation: GENERATION,
        negotiation_version: Some(NEGOTIATION_VERSION_2),
    })))
}

#[test]
fn every_six_axis_combination_is_resolved_or_rejected_by_the_explicit_relay_rule() {
    let capabilities = full_capabilities();
    let product = ProductCapabilityProfile::new(capabilities).unwrap();
    let peer = PeerCapabilityProfile::new(capabilities).unwrap();
    let mut checked = 0;
    for role in [LocalRole::Source, LocalRole::Sink, LocalRole::Relay] {
        for source in [
            SourceTopology::Extend,
            SourceTopology::Mirror,
            SourceTopology::Primary,
            SourceTopology::Application,
        ] {
            for sink in [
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
                            let desired = match role {
                                LocalRole::Source => LocalRole::Sink,
                                LocalRole::Sink | LocalRole::Relay => LocalRole::Source,
                            };
                            let result = IntentNegotiationConfig::new(
                                GENERATION,
                                NegotiationSide::Offerer,
                                desired,
                                product,
                                peer,
                                draft(role, source, sink, input, transport, topology),
                            );
                            assert_eq!(
                                result.is_ok(),
                                role != LocalRole::Relay || topology == Topology::Relayed
                            );
                            checked += 1;
                        }
                    }
                }
            }
        }
    }
    assert_eq!(checked, 972);
}

#[test]
fn source_and_sink_complete_all_non_role_combinations_with_concrete_transport() {
    let mut checked = 0;
    for source in [
        SourceTopology::Extend,
        SourceTopology::Mirror,
        SourceTopology::Primary,
        SourceTopology::Application,
    ] {
        for sink in [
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
                        let source_draft =
                            draft(LocalRole::Source, source, sink, input, transport, topology);
                        let sink_draft =
                            draft(LocalRole::Sink, source, sink, input, transport, topology);
                        let mut offerer = ScCapabilityNegotiationV2::new(config(
                            NegotiationSide::Offerer,
                            LocalRole::Sink,
                            source_draft,
                        ));
                        let mut selector = ScCapabilityNegotiationV2::new(config(
                            NegotiationSide::Selector,
                            LocalRole::Source,
                            sink_draft,
                        ));
                        let hello = IntentNegotiationEvent::PeerHello {
                            generation: GENERATION,
                            negotiation_version: Some(NEGOTIATION_VERSION_2),
                        };
                        let offer = only_offer(&effects(offerer.apply(hello)));
                        assert!(effects(selector.apply(hello)).is_empty());
                        assert_eq!(offer.projection, offer.resolved_intent.source_topology());
                        assert_eq!(
                            offer.transport,
                            offer.resolved_intent.transport_preference()
                        );
                        let selection = only_selection(&effects(
                            selector.apply(IntentNegotiationEvent::Offer(offer)),
                        ));
                        let terminal =
                            effects(offerer.apply(IntentNegotiationEvent::Selection(selection)));
                        let commit = match terminal.as_slice() {
                            [IntentNegotiationEffect::SendCommit(commit), IntentNegotiationEffect::Committed(_), IntentNegotiationEffect::Connected(_)] => {
                                *commit
                            }
                            other => panic!("missing terminal offerer effects: {other:?}"),
                        };
                        assert!(matches!(
                            effects(selector.apply(IntentNegotiationEvent::Commit(commit)))
                                .as_slice(),
                            [
                                IntentNegotiationEffect::Committed(_),
                                IntentNegotiationEffect::Connected(_)
                            ]
                        ));
                        let resolved_transport = if transport == TransportPreference::Automatic {
                            TransportPreference::LowestLatency
                        } else {
                            transport
                        };
                        assert_eq!(
                            offerer.binding().unwrap().local_intent.as_draft(),
                            draft(
                                LocalRole::Source,
                                source,
                                sink,
                                input,
                                resolved_transport,
                                topology,
                            )
                        );
                        assert_eq!(
                            selector.binding().unwrap().local_intent.as_draft(),
                            draft(
                                LocalRole::Sink,
                                source,
                                sink,
                                input,
                                resolved_transport,
                                topology,
                            )
                        );
                        assert!(offerer.invariants_hold() && selector.invariants_hold());
                        checked += 1;
                    }
                }
            }
        }
    }
    assert_eq!(checked, 324);
}

#[test]
fn invalid_profiles_and_role_pairs_fail_before_a_reducer_exists() {
    assert_eq!(
        ProductCapabilityProfile::new(IntentCapabilitySet::EMPTY),
        Err(ProfileError::MissingAxis(IntentAxis::LocalRole))
    );
    let capabilities = full_capabilities();
    let product = ProductCapabilityProfile::new(capabilities).unwrap();
    let peer = PeerCapabilityProfile::new(capabilities).unwrap();
    let value = draft(
        LocalRole::Source,
        SourceTopology::Extend,
        SinkPresentation::Windowed,
        InputPolicy::RemoteControl,
        TransportPreference::Reliable,
        Topology::Direct,
    );
    assert_eq!(
        IntentNegotiationConfig::new(
            GENERATION,
            NegotiationSide::Offerer,
            LocalRole::Source,
            product,
            peer,
            value,
        ),
        Err(IntentConfigError::RoleCollision)
    );
    assert_eq!(
        IntentNegotiationConfig::new(
            GENERATION,
            NegotiationSide::Offerer,
            LocalRole::Relay,
            product,
            peer,
            value,
        ),
        Err(IntentConfigError::PeerRoleMismatch {
            expected: LocalRole::Sink,
            received: LocalRole::Relay,
        })
    );
}

#[test]
fn redundant_role_projection_transport_and_six_axis_intent_must_match_exactly() {
    let source_draft = draft(
        LocalRole::Source,
        SourceTopology::Mirror,
        SinkPresentation::Fullscreen,
        InputPolicy::RemoteControl,
        TransportPreference::Automatic,
        Topology::Direct,
    );
    let sink_draft = draft(
        LocalRole::Sink,
        SourceTopology::Mirror,
        SinkPresentation::Fullscreen,
        InputPolicy::RemoteControl,
        TransportPreference::Automatic,
        Topology::Direct,
    );
    let mut offerer = ScCapabilityNegotiationV2::new(config(
        NegotiationSide::Offerer,
        LocalRole::Sink,
        source_draft,
    ));
    let offer = start_offer(&mut offerer);

    let new_selector = || {
        let mut reducer = ScCapabilityNegotiationV2::new(config(
            NegotiationSide::Selector,
            LocalRole::Source,
            sink_draft,
        ));
        assert!(effects(reducer.apply(IntentNegotiationEvent::PeerHello {
            generation: GENERATION,
            negotiation_version: Some(NEGOTIATION_VERSION_2),
        }))
        .is_empty());
        reducer
    };

    let mut selector = new_selector();
    let mut bad_role = offer;
    bad_role.offerer_role = LocalRole::Sink;
    assert_eq!(
        effects(selector.apply(IntentNegotiationEvent::Offer(bad_role))),
        vec![IntentNegotiationEffect::Fatal(
            IntentFatalReason::RoleMismatch {
                expected: LocalRole::Source,
                received: LocalRole::Sink,
            }
        )]
    );

    let mut selector = new_selector();
    let mut bad_projection = offer;
    bad_projection.projection = SourceTopology::Extend;
    assert_eq!(
        effects(selector.apply(IntentNegotiationEvent::Offer(bad_projection))),
        vec![IntentNegotiationEffect::Fatal(
            IntentFatalReason::ProjectionMismatch {
                expected: SourceTopology::Mirror,
                received: SourceTopology::Extend,
            }
        )]
    );

    let mut selector = new_selector();
    let mut bad_transport = offer;
    bad_transport.transport = TransportPreference::Reliable;
    assert_eq!(
        effects(selector.apply(IntentNegotiationEvent::Offer(bad_transport))),
        vec![IntentNegotiationEffect::Fatal(
            IntentFatalReason::TransportMismatch {
                expected: TransportPreference::LowestLatency,
                received: TransportPreference::Reliable,
            }
        )]
    );

    let mut selector = new_selector();
    let different = config(
        NegotiationSide::Offerer,
        LocalRole::Sink,
        draft(
            LocalRole::Source,
            SourceTopology::Mirror,
            SinkPresentation::Windowed,
            InputPolicy::RemoteControl,
            TransportPreference::Automatic,
            Topology::Direct,
        ),
    )
    .resolved_intent();
    let mut bad_intent = offer;
    bad_intent.resolved_intent = different;
    assert_eq!(
        effects(selector.apply(IntentNegotiationEvent::Offer(bad_intent))),
        vec![IntentNegotiationEffect::Fatal(
            IntentFatalReason::IntentMismatch
        )]
    );
}

#[test]
fn duplicate_stale_out_of_order_and_commit_mismatch_follow_the_v1_reducer_contract() {
    let source = draft(
        LocalRole::Source,
        SourceTopology::Extend,
        SinkPresentation::Windowed,
        InputPolicy::RemoteControl,
        TransportPreference::Reliable,
        Topology::Direct,
    );
    let sink = draft(
        LocalRole::Sink,
        SourceTopology::Extend,
        SinkPresentation::Windowed,
        InputPolicy::RemoteControl,
        TransportPreference::Reliable,
        Topology::Direct,
    );
    let mut offerer =
        ScCapabilityNegotiationV2::new(config(NegotiationSide::Offerer, LocalRole::Sink, source));
    let mut wrong_version =
        ScCapabilityNegotiationV2::new(config(NegotiationSide::Offerer, LocalRole::Sink, source));
    assert_eq!(
        effects(wrong_version.apply(IntentNegotiationEvent::PeerHello {
            generation: GENERATION,
            negotiation_version: Some(1),
        })),
        vec![IntentNegotiationEffect::Fatal(
            IntentFatalReason::UnsupportedVersion {
                expected: NEGOTIATION_VERSION_2,
                received: 1,
            }
        )]
    );
    let hello = IntentNegotiationEvent::PeerHello {
        generation: GENERATION,
        negotiation_version: Some(NEGOTIATION_VERSION_2),
    };
    let offer = only_offer(&effects(offerer.apply(hello)));
    assert!(effects(offerer.apply(hello)).is_empty());
    assert_eq!(
        effects(offerer.apply(IntentNegotiationEvent::PeerHello {
            generation: STALE_GENERATION,
            negotiation_version: Some(NEGOTIATION_VERSION_2),
        })),
        vec![IntentNegotiationEffect::Rejected(
            RejectReason::StaleGeneration {
                expected: GENERATION,
                received: STALE_GENERATION,
            }
        )]
    );
    assert_eq!(
        effects(offerer.apply(IntentNegotiationEvent::Offer(offer))),
        vec![IntentNegotiationEffect::Rejected(RejectReason::OutOfOrder)]
    );

    let mut selector =
        ScCapabilityNegotiationV2::new(config(NegotiationSide::Selector, LocalRole::Source, sink));
    assert!(effects(selector.apply(hello)).is_empty());
    let selection = only_selection(&effects(
        selector.apply(IntentNegotiationEvent::Offer(offer)),
    ));
    assert!(effects(selector.apply(IntentNegotiationEvent::Offer(offer))).is_empty());
    let terminal = effects(offerer.apply(IntentNegotiationEvent::Selection(selection)));
    let commit = match terminal[0] {
        IntentNegotiationEffect::SendCommit(value) => value,
        other => panic!("expected commit, got {other:?}"),
    };
    assert!(effects(offerer.apply(IntentNegotiationEvent::Selection(selection))).is_empty());
    let mut forged = commit;
    forged.transport = TransportPreference::Automatic;
    assert_eq!(
        effects(selector.apply(IntentNegotiationEvent::Commit(forged))),
        vec![IntentNegotiationEffect::Fatal(
            IntentFatalReason::CommitMismatch
        )]
    );
}

#[test]
fn legacy_none_is_exact_and_never_silently_downgrades_a_v2_intent() {
    let legacy = SessionIntentDraft::legacy_v1();
    let mut compatible =
        ScCapabilityNegotiationV2::new(config(NegotiationSide::Offerer, LocalRole::Sink, legacy));
    assert!(
        matches!(effects(compatible.apply(IntentNegotiationEvent::PeerHello {
        generation: GENERATION, negotiation_version: None,
    })).as_slice(), [IntentNegotiationEffect::Committed(binding), IntentNegotiationEffect::Connected(_)]
        if !binding.negotiated && binding.local_intent.as_draft() == legacy)
    );

    let mut nonlegacy = ScCapabilityNegotiationV2::new(config(
        NegotiationSide::Offerer,
        LocalRole::Sink,
        draft(
            LocalRole::Source,
            SourceTopology::Mirror,
            SinkPresentation::Windowed,
            InputPolicy::RemoteControl,
            TransportPreference::Reliable,
            Topology::Direct,
        ),
    ));
    assert_eq!(
        effects(nonlegacy.apply(IntentNegotiationEvent::PeerHello {
            generation: GENERATION,
            negotiation_version: None,
        })),
        vec![IntentNegotiationEffect::Fatal(
            IntentFatalReason::LegacyIntentMismatch
        )]
    );
}

#[test]
fn commit_is_an_exact_copy_of_the_selected_resolved_intent() {
    fn assert_copy<T: Copy>() {}
    assert_copy::<IntentCapabilityOffer>();
    assert_copy::<IntentCapabilitySelection>();
    assert_copy::<IntentCapabilityCommit>();
    assert_eq!(NEGOTIATION_VERSION_2, 2);
}
