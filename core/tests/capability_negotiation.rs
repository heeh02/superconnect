use std::panic::{catch_unwind, AssertUnwindSafe};

use superconnect_core::capability::{
    CapabilityCommit, CapabilityId, CapabilityOffer, CapabilitySelection, CapabilitySet,
    ConfigError, FatalReason, MediaRole, NegotiationConfig, NegotiationEffect, NegotiationEvent,
    NegotiationSide, ProjectionIntent, RejectReason, ScCapabilityNegotiation, SessionBinding,
    TransportKind, MAX_NEGOTIATION_EFFECTS, NEGOTIATION_VERSION_1,
};
use superconnect_core::SessionGeneration;

const GENERATION: SessionGeneration = SessionGeneration::new(41);
const OLD_GENERATION: SessionGeneration = SessionGeneration::new(40);

fn authorized(role: MediaRole, projection: ProjectionIntent) -> CapabilitySet {
    CapabilitySet::EMPTY
        .with_role(role)
        .with_projection(projection)
        .with_transport(TransportKind::Tcp)
}

fn config(
    side: NegotiationSide,
    local_role: MediaRole,
    desired_peer_role: MediaRole,
    projection: ProjectionIntent,
) -> NegotiationConfig {
    NegotiationConfig::new(
        GENERATION,
        side,
        local_role,
        desired_peer_role,
        projection,
        authorized(local_role, projection),
    )
    .expect("test configuration must be valid")
}

fn effects(batch: superconnect_core::capability::NegotiationEffects) -> Vec<NegotiationEffect> {
    batch.iter().copied().collect()
}

fn only_offer(effects: &[NegotiationEffect]) -> CapabilityOffer {
    match effects {
        [NegotiationEffect::SendOffer(offer)] => *offer,
        other => panic!("expected one offer, got {other:?}"),
    }
}

fn only_selection(effects: &[NegotiationEffect]) -> CapabilitySelection {
    match effects {
        [NegotiationEffect::SendSelection(selection)] => *selection,
        other => panic!("expected one selection, got {other:?}"),
    }
}

fn finish_new_protocol(
    offerer: &mut ScCapabilityNegotiation,
    selector: &mut ScCapabilityNegotiation,
) -> (CapabilityOffer, CapabilitySelection, CapabilityCommit) {
    let offer = only_offer(&effects(offerer.apply(NegotiationEvent::PeerHello {
        generation: GENERATION,
        negotiation_version: Some(NEGOTIATION_VERSION_1),
    })));
    assert!(effects(selector.apply(NegotiationEvent::PeerHello {
        generation: GENERATION,
        negotiation_version: Some(NEGOTIATION_VERSION_1),
    }))
    .is_empty());
    let selection = only_selection(&effects(selector.apply(NegotiationEvent::Offer(offer))));
    let offerer_effects = effects(offerer.apply(NegotiationEvent::Selection(selection)));
    let commit = match offerer_effects.as_slice() {
        [NegotiationEffect::SendCommit(commit), NegotiationEffect::Committed(_), NegotiationEffect::Connected(_)] => {
            *commit
        }
        other => panic!("expected commit and terminal effects, got {other:?}"),
    };
    assert!(matches!(
        effects(selector.apply(NegotiationEvent::Commit(commit))).as_slice(),
        [
            NegotiationEffect::Committed(_),
            NegotiationEffect::Connected(_)
        ]
    ));
    (offer, selection, commit)
}

#[test]
fn wire_ids_and_capability_storage_are_fixed_width() {
    fn assert_copy<T: Copy>() {}

    assert_copy::<CapabilitySet>();
    assert_copy::<NegotiationConfig>();
    assert_copy::<NegotiationEvent>();
    assert_copy::<NegotiationEffect>();
    assert_eq!(std::mem::size_of::<CapabilitySet>(), 8);
    assert_eq!(MediaRole::Host as u8, 1);
    assert_eq!(MediaRole::Receiver as u8, 2);
    assert_eq!(ProjectionIntent::Extend as u8, 1);
    assert_eq!(ProjectionIntent::Mirror as u8, 2);
    assert_eq!(ProjectionIntent::Primary as u8, 3);
    assert_eq!(TransportKind::Tcp as u8, 1);
    assert_eq!(CapabilityId::MediaHost as u8, 0);
    assert_eq!(CapabilityId::MediaReceiver as u8, 1);
    assert_eq!(CapabilityId::ProjectionExtend as u8, 8);
    assert_eq!(CapabilityId::ProjectionMirror as u8, 9);
    assert_eq!(CapabilityId::ProjectionPrimary as u8, 10);
    assert_eq!(CapabilityId::TransportTcp as u8, 16);
    assert_eq!(MAX_NEGOTIATION_EFFECTS, 3);
}

#[test]
fn legacy_peer_without_offer_uses_frozen_host_receiver_tcp_extend_binding() {
    let mut mac_side = ScCapabilityNegotiation::new(config(
        NegotiationSide::Offerer,
        MediaRole::Host,
        MediaRole::Receiver,
        ProjectionIntent::Extend,
    ));
    let mut tablet_side = ScCapabilityNegotiation::new(config(
        NegotiationSide::Selector,
        MediaRole::Receiver,
        MediaRole::Host,
        ProjectionIntent::Extend,
    ));

    let mac_binding = SessionBinding {
        local_role: MediaRole::Host,
        peer_role: MediaRole::Receiver,
        projection: ProjectionIntent::Extend,
        transport: TransportKind::Tcp,
        negotiated: false,
    };
    let tablet_binding = SessionBinding {
        local_role: MediaRole::Receiver,
        peer_role: MediaRole::Host,
        projection: ProjectionIntent::Extend,
        transport: TransportKind::Tcp,
        negotiated: false,
    };

    assert_eq!(
        effects(mac_side.apply(NegotiationEvent::PeerHello {
            generation: GENERATION,
            negotiation_version: None,
        })),
        vec![
            NegotiationEffect::Committed(mac_binding),
            NegotiationEffect::Connected(mac_binding),
        ]
    );
    assert_eq!(
        effects(tablet_side.apply(NegotiationEvent::PeerHello {
            generation: GENERATION,
            negotiation_version: None,
        })),
        vec![
            NegotiationEffect::Committed(tablet_binding),
            NegotiationEffect::Connected(tablet_binding),
        ]
    );
    assert_eq!(mac_side.binding(), Some(mac_binding));
    assert_eq!(tablet_side.binding(), Some(tablet_binding));

    assert!(effects(mac_side.apply(NegotiationEvent::PeerHello {
        generation: GENERATION,
        negotiation_version: None,
    }))
    .is_empty());
}

#[test]
fn media_role_is_independent_from_which_side_offers() {
    for (offerer_role, selector_role) in [
        (MediaRole::Host, MediaRole::Receiver),
        (MediaRole::Receiver, MediaRole::Host),
    ] {
        let mut offerer = ScCapabilityNegotiation::new(config(
            NegotiationSide::Offerer,
            offerer_role,
            selector_role,
            ProjectionIntent::Extend,
        ));
        let mut selector = ScCapabilityNegotiation::new(config(
            NegotiationSide::Selector,
            selector_role,
            offerer_role,
            ProjectionIntent::Extend,
        ));

        finish_new_protocol(&mut offerer, &mut selector);
        assert_eq!(
            offerer.binding().map(|value| value.local_role),
            Some(offerer_role)
        );
        assert_eq!(
            selector.binding().map(|value| value.local_role),
            Some(selector_role)
        );
    }
}

#[test]
fn authorized_extend_and_mirror_are_selected_without_product_tier_knowledge() {
    for projection in [ProjectionIntent::Extend, ProjectionIntent::Mirror] {
        let mut offerer = ScCapabilityNegotiation::new(config(
            NegotiationSide::Offerer,
            MediaRole::Host,
            MediaRole::Receiver,
            projection,
        ));
        let mut selector = ScCapabilityNegotiation::new(config(
            NegotiationSide::Selector,
            MediaRole::Receiver,
            MediaRole::Host,
            projection,
        ));

        finish_new_protocol(&mut offerer, &mut selector);
        assert_eq!(
            offerer.binding().map(|value| value.projection),
            Some(projection)
        );
        assert_eq!(
            selector.binding().map(|value| value.projection),
            Some(projection)
        );
    }
}

#[test]
fn accepted_peer_role_must_equal_the_local_desired_peer_role() {
    let mut offerer = ScCapabilityNegotiation::new(config(
        NegotiationSide::Offerer,
        MediaRole::Host,
        MediaRole::Receiver,
        ProjectionIntent::Extend,
    ));
    let offer = only_offer(&effects(offerer.apply(NegotiationEvent::PeerHello {
        generation: GENERATION,
        negotiation_version: Some(NEGOTIATION_VERSION_1),
    })));
    let forged = CapabilitySelection {
        generation: GENERATION,
        negotiation_version: NEGOTIATION_VERSION_1,
        offerer_role: offer.local_role,
        selector_role: MediaRole::Host,
        projection: offer.projection,
        transport: offer.transport,
    };

    assert_eq!(
        effects(offerer.apply(NegotiationEvent::Selection(forged))),
        vec![NegotiationEffect::Fatal(FatalReason::RoleMismatch {
            expected: MediaRole::Receiver,
            received: MediaRole::Host,
        })]
    );
    assert_eq!(offerer.binding(), None);
}

#[test]
fn peer_cannot_select_a_projection_missing_from_local_authorized_capabilities() {
    let mut selector = ScCapabilityNegotiation::new(config(
        NegotiationSide::Selector,
        MediaRole::Receiver,
        MediaRole::Host,
        ProjectionIntent::Extend,
    ));
    assert!(effects(selector.apply(NegotiationEvent::PeerHello {
        generation: GENERATION,
        negotiation_version: Some(NEGOTIATION_VERSION_1),
    }))
    .is_empty());
    let unauthorized_offer = CapabilityOffer {
        generation: GENERATION,
        negotiation_version: NEGOTIATION_VERSION_1,
        capabilities: authorized(MediaRole::Host, ProjectionIntent::Mirror),
        local_role: MediaRole::Host,
        desired_peer_role: MediaRole::Receiver,
        projection: ProjectionIntent::Mirror,
        transport: TransportKind::Tcp,
    };

    assert_eq!(
        effects(selector.apply(NegotiationEvent::Offer(unauthorized_offer))),
        vec![NegotiationEffect::Fatal(
            FatalReason::UnsupportedCapability {
                capability: CapabilityId::ProjectionMirror,
            }
        )]
    );
}

#[test]
fn duplicate_messages_are_idempotent_and_terminal_effects_are_emitted_once() {
    let mut offerer = ScCapabilityNegotiation::new(config(
        NegotiationSide::Offerer,
        MediaRole::Host,
        MediaRole::Receiver,
        ProjectionIntent::Mirror,
    ));
    let mut selector = ScCapabilityNegotiation::new(config(
        NegotiationSide::Selector,
        MediaRole::Receiver,
        MediaRole::Host,
        ProjectionIntent::Mirror,
    ));
    let hello = NegotiationEvent::PeerHello {
        generation: GENERATION,
        negotiation_version: Some(NEGOTIATION_VERSION_1),
    };
    let offer = only_offer(&effects(offerer.apply(hello)));
    assert!(effects(offerer.apply(hello)).is_empty());
    assert!(effects(selector.apply(hello)).is_empty());
    let selection = only_selection(&effects(selector.apply(NegotiationEvent::Offer(offer))));
    assert!(effects(selector.apply(NegotiationEvent::Offer(offer))).is_empty());

    let terminal = effects(offerer.apply(NegotiationEvent::Selection(selection)));
    let commit = match terminal.as_slice() {
        [NegotiationEffect::SendCommit(commit), ..] => *commit,
        other => panic!("missing commit: {other:?}"),
    };
    assert_eq!(
        terminal
            .iter()
            .filter(|effect| matches!(effect, NegotiationEffect::Committed(_)))
            .count(),
        1
    );
    assert_eq!(
        terminal
            .iter()
            .filter(|effect| matches!(effect, NegotiationEffect::Connected(_)))
            .count(),
        1
    );
    assert!(effects(offerer.apply(NegotiationEvent::Selection(selection))).is_empty());

    let selector_terminal = effects(selector.apply(NegotiationEvent::Commit(commit)));
    assert_eq!(selector_terminal.len(), 2);
    assert!(effects(selector.apply(NegotiationEvent::Commit(commit))).is_empty());
}

#[test]
fn out_of_order_and_stale_generation_are_rejected_without_advancing_state() {
    let mut selector = ScCapabilityNegotiation::new(config(
        NegotiationSide::Selector,
        MediaRole::Receiver,
        MediaRole::Host,
        ProjectionIntent::Extend,
    ));
    let premature_commit = CapabilityCommit {
        generation: GENERATION,
        negotiation_version: NEGOTIATION_VERSION_1,
        offerer_role: MediaRole::Host,
        selector_role: MediaRole::Receiver,
        projection: ProjectionIntent::Extend,
        transport: TransportKind::Tcp,
    };
    assert_eq!(
        effects(selector.apply(NegotiationEvent::Commit(premature_commit))),
        vec![NegotiationEffect::Rejected(RejectReason::OutOfOrder)]
    );
    assert_eq!(selector.binding(), None);

    assert_eq!(
        effects(selector.apply(NegotiationEvent::PeerHello {
            generation: OLD_GENERATION,
            negotiation_version: Some(NEGOTIATION_VERSION_1),
        })),
        vec![NegotiationEffect::Rejected(RejectReason::StaleGeneration {
            expected: GENERATION,
            received: OLD_GENERATION,
        })]
    );
    assert_eq!(
        effects(selector.apply(NegotiationEvent::PeerHello {
            generation: SessionGeneration::INVALID,
            negotiation_version: Some(NEGOTIATION_VERSION_1),
        })),
        vec![NegotiationEffect::Rejected(RejectReason::StaleGeneration {
            expected: GENERATION,
            received: SessionGeneration::INVALID,
        })]
    );
    assert_eq!(selector.binding(), None);
}

#[test]
fn unknown_capability_bits_are_never_selected() {
    let unknown = CapabilitySet::from_bits(1_u64 << 63);
    assert_eq!(unknown.known_bits(), 0);

    let mut offerer = ScCapabilityNegotiation::new(config(
        NegotiationSide::Offerer,
        MediaRole::Host,
        MediaRole::Receiver,
        ProjectionIntent::Extend,
    ));
    let mut selector = ScCapabilityNegotiation::new(config(
        NegotiationSide::Selector,
        MediaRole::Receiver,
        MediaRole::Host,
        ProjectionIntent::Extend,
    ));
    let mut offer = only_offer(&effects(offerer.apply(NegotiationEvent::PeerHello {
        generation: GENERATION,
        negotiation_version: Some(NEGOTIATION_VERSION_1),
    })));
    offer.capabilities = offer.capabilities.union(unknown);
    assert!(effects(selector.apply(NegotiationEvent::PeerHello {
        generation: GENERATION,
        negotiation_version: Some(NEGOTIATION_VERSION_1),
    }))
    .is_empty());
    let selection = only_selection(&effects(selector.apply(NegotiationEvent::Offer(offer))));
    assert_eq!(selection.offerer_role, MediaRole::Host);
    assert_eq!(selection.selector_role, MediaRole::Receiver);
    assert_eq!(selection.projection, ProjectionIntent::Extend);
    assert_eq!(selection.transport, TransportKind::Tcp);
}

#[test]
fn invalid_local_configuration_is_rejected_without_runtime_panics() {
    assert_eq!(
        NegotiationConfig::new(
            SessionGeneration::INVALID,
            NegotiationSide::Offerer,
            MediaRole::Host,
            MediaRole::Receiver,
            ProjectionIntent::Extend,
            authorized(MediaRole::Host, ProjectionIntent::Extend),
        ),
        Err(ConfigError::InvalidGeneration)
    );
    assert_eq!(
        NegotiationConfig::new(
            GENERATION,
            NegotiationSide::Offerer,
            MediaRole::Host,
            MediaRole::Host,
            ProjectionIntent::Extend,
            authorized(MediaRole::Host, ProjectionIntent::Extend),
        ),
        Err(ConfigError::RoleCollision)
    );
    assert_eq!(
        NegotiationConfig::new(
            GENERATION,
            NegotiationSide::Offerer,
            MediaRole::Host,
            MediaRole::Receiver,
            ProjectionIntent::Mirror,
            authorized(MediaRole::Host, ProjectionIntent::Extend),
        ),
        Err(ConfigError::MissingCapability {
            capability: CapabilityId::ProjectionMirror,
        })
    );
}

#[test]
fn randomized_events_preserve_bounds_and_terminal_effect_uniqueness() {
    let mut reducer = ScCapabilityNegotiation::new(config(
        NegotiationSide::Offerer,
        MediaRole::Receiver,
        MediaRole::Host,
        ProjectionIntent::Primary,
    ));
    let valid_offer = CapabilityOffer {
        generation: GENERATION,
        negotiation_version: NEGOTIATION_VERSION_1,
        capabilities: authorized(MediaRole::Host, ProjectionIntent::Primary),
        local_role: MediaRole::Host,
        desired_peer_role: MediaRole::Receiver,
        projection: ProjectionIntent::Primary,
        transport: TransportKind::Tcp,
    };
    let valid_selection = CapabilitySelection {
        generation: GENERATION,
        negotiation_version: NEGOTIATION_VERSION_1,
        offerer_role: MediaRole::Receiver,
        selector_role: MediaRole::Host,
        projection: ProjectionIntent::Primary,
        transport: TransportKind::Tcp,
    };
    let valid_commit = CapabilityCommit::from_selection(valid_selection);
    let mut seed = 0x9e37_79b9_7f4a_7c15_u64;
    let mut committed_count = 0;
    let mut connected_count = 0;

    let result = catch_unwind(AssertUnwindSafe(|| {
        for _ in 0..10_000 {
            seed ^= seed << 7;
            seed ^= seed >> 9;
            seed ^= seed << 8;
            let generation = if seed & 1 == 0 {
                GENERATION
            } else {
                SessionGeneration::new(GENERATION.get().wrapping_add(seed | 1))
            };
            let event = match (seed >> 1) & 3 {
                0 => NegotiationEvent::PeerHello {
                    generation,
                    negotiation_version: if seed & 8 == 0 {
                        Some(NEGOTIATION_VERSION_1)
                    } else {
                        None
                    },
                },
                1 => NegotiationEvent::Offer(CapabilityOffer {
                    generation,
                    ..valid_offer
                }),
                2 => NegotiationEvent::Selection(CapabilitySelection {
                    generation,
                    ..valid_selection
                }),
                _ => NegotiationEvent::Commit(CapabilityCommit {
                    generation,
                    ..valid_commit
                }),
            };
            let emitted = reducer.apply(event);
            assert!(emitted.len() <= MAX_NEGOTIATION_EFFECTS);
            committed_count += emitted
                .iter()
                .filter(|effect| matches!(effect, NegotiationEffect::Committed(_)))
                .count();
            connected_count += emitted
                .iter()
                .filter(|effect| matches!(effect, NegotiationEffect::Connected(_)))
                .count();
            assert!(reducer.invariants_hold());
        }
    }));

    assert!(result.is_ok());
    assert!(committed_count <= 1);
    assert!(connected_count <= 1);
}
