use std::collections::HashSet;
use std::panic::{catch_unwind, AssertUnwindSafe};

use superconnect_core::{
    DriverOperationId, InputKind, InputOwnershipConfig, InputOwnershipConfigError,
    InputOwnershipEffect, InputOwnershipEvent, InputOwnershipFatalReason, InputOwnershipState,
    InputSequence, RemoteResetId, ResetSendOutcome, ScInputOwnership, SessionGeneration,
    MAX_INPUT_OWNERSHIP_EFFECTS,
};

fn generation(value: u64) -> SessionGeneration {
    let generation = SessionGeneration::new(value);
    assert_ne!(generation, SessionGeneration::INVALID);
    generation
}

fn sequence(value: u64) -> InputSequence {
    InputSequence::new(value).expect("test sequence is non-zero")
}

fn driver_id(value: u64) -> DriverOperationId {
    DriverOperationId::new(value).expect("test driver id is non-zero")
}

fn reset_id(value: u64) -> RemoteResetId {
    RemoteResetId::new(value).expect("test reset id is non-zero")
}

fn effects(batch: superconnect_core::InputOwnershipEffects) -> Vec<InputOwnershipEffect> {
    batch.iter().copied().collect()
}

fn begin(reducer: &mut ScInputOwnership, session: SessionGeneration) -> DriverOperationId {
    let emitted = effects(reducer.apply(InputOwnershipEvent::Begin {
        generation: session,
    }));
    match emitted.as_slice() {
        [InputOwnershipEffect::InstallDriver {
            generation,
            driver_id,
        }, InputOwnershipEffect::OwnershipChanged {
            generation: changed_generation,
            state: InputOwnershipState::Arming,
        }] if *generation == session && *changed_generation == session => *driver_id,
        other => panic!("expected install + arming effects, got {other:?}"),
    }
}

fn make_remote(reducer: &mut ScInputOwnership, session: SessionGeneration) -> DriverOperationId {
    let driver_id = begin(reducer, session);
    assert_eq!(
        effects(reducer.apply(InputOwnershipEvent::DriverReady {
            generation: session,
            driver_id,
        })),
        vec![InputOwnershipEffect::OwnershipChanged {
            generation: session,
            state: InputOwnershipState::Remote,
        }]
    );
    driver_id
}

fn emitted_reset_id(emitted: &[InputOwnershipEffect]) -> RemoteResetId {
    emitted
        .iter()
        .find_map(|effect| match effect {
            InputOwnershipEffect::SendRemoteReset { reset_id, .. } => Some(*reset_id),
            _ => None,
        })
        .expect("release transaction must contain a reset id")
}

fn finish_release(
    reducer: &mut ScInputOwnership,
    session: SessionGeneration,
    driver_id: DriverOperationId,
    reset_id: RemoteResetId,
) {
    assert!(
        effects(reducer.apply(InputOwnershipEvent::ResetSendSettled {
            generation: session,
            reset_id,
            outcome: ResetSendOutcome::Sent,
        }))
        .is_empty()
    );
    assert_eq!(
        effects(reducer.apply(InputOwnershipEvent::DriverReleased {
            generation: session,
            driver_id,
        })),
        vec![InputOwnershipEffect::OwnershipChanged {
            generation: session,
            state: InputOwnershipState::Local,
        }]
    );
}

#[test]
fn typed_ids_reject_zero_and_configuration_rejects_zero_action_id() {
    assert_eq!(SessionGeneration::new(0), SessionGeneration::INVALID);
    assert_eq!(InputSequence::new(0), None);
    assert_eq!(DriverOperationId::new(0), None);
    assert_eq!(RemoteResetId::new(0), None);
    assert_eq!(
        InputOwnershipConfig::new(0),
        Err(InputOwnershipConfigError::InvalidFirstActionId)
    );
}

#[test]
fn invalid_shared_session_generation_is_ignored_by_every_event() {
    let mut reducer = ScInputOwnership::new(InputOwnershipConfig::default());
    assert!(effects(reducer.apply(InputOwnershipEvent::Begin {
        generation: SessionGeneration::INVALID,
    }))
    .is_empty());
    assert_eq!(reducer.state(), InputOwnershipState::Local);
    assert_eq!(reducer.active_generation(), None);

    let session = generation(5);
    let installed_driver = make_remote(&mut reducer, session);
    assert_eq!(installed_driver, driver_id(1));
    let invalid_events = [
        InputOwnershipEvent::Begin {
            generation: SessionGeneration::INVALID,
        },
        InputOwnershipEvent::DriverReady {
            generation: SessionGeneration::INVALID,
            driver_id: installed_driver,
        },
        InputOwnershipEvent::DriverFailed {
            generation: SessionGeneration::INVALID,
            driver_id: installed_driver,
        },
        InputOwnershipEvent::InputKeyOrPointer {
            generation: SessionGeneration::INVALID,
            sequence: sequence(1),
            kind: InputKind::Pointer,
        },
        InputOwnershipEvent::EscapeGesture {
            generation: SessionGeneration::INVALID,
        },
        InputOwnershipEvent::ReleaseRequested {
            generation: SessionGeneration::INVALID,
        },
        InputOwnershipEvent::ConnectionLost {
            generation: SessionGeneration::INVALID,
        },
        InputOwnershipEvent::DriverReleased {
            generation: SessionGeneration::INVALID,
            driver_id: installed_driver,
        },
        InputOwnershipEvent::ResetSendSettled {
            generation: SessionGeneration::INVALID,
            reset_id: reset_id(2),
            outcome: ResetSendOutcome::Sent,
        },
    ];
    for event in invalid_events {
        assert!(effects(reducer.apply(event)).is_empty());
        assert_eq!(reducer.state(), InputOwnershipState::Remote);
        assert_eq!(reducer.active_generation(), Some(session));
        assert!(reducer.invariants_hold());
    }
}

#[test]
fn stateful_handle_is_neither_clone_nor_copy() {
    trait AmbiguousIfCopy<A> {
        fn marker() {}
    }
    impl<T: ?Sized> AmbiguousIfCopy<()> for T {}
    struct CopyMarker;
    impl<T: Copy> AmbiguousIfCopy<CopyMarker> for T {}

    trait AmbiguousIfClone<A> {
        fn marker() {}
    }
    impl<T: ?Sized> AmbiguousIfClone<()> for T {}
    struct CloneMarker;
    impl<T: Clone> AmbiguousIfClone<CloneMarker> for T {}

    <ScInputOwnership as AmbiguousIfCopy<_>>::marker();
    <ScInputOwnership as AmbiguousIfClone<_>>::marker();
}

#[test]
fn remote_trace_forwards_semantic_input_but_never_forwards_escape() {
    let session = generation(7);
    let mut reducer = ScInputOwnership::new(InputOwnershipConfig::default());
    let driver_id = make_remote(&mut reducer, session);

    assert_eq!(
        effects(reducer.apply(InputOwnershipEvent::InputKeyOrPointer {
            generation: session,
            sequence: sequence(1),
            kind: InputKind::Pointer,
        })),
        vec![InputOwnershipEffect::ForwardInput {
            generation: session,
            sequence: sequence(1),
            kind: InputKind::Pointer,
        }]
    );

    let escape_effects = effects(reducer.apply(InputOwnershipEvent::EscapeGesture {
        generation: session,
    }));
    let reset_id = emitted_reset_id(&escape_effects);
    assert_eq!(
        escape_effects,
        vec![
            InputOwnershipEffect::SendRemoteReset {
                generation: session,
                reset_id,
            },
            InputOwnershipEffect::ReleaseDriver {
                generation: session,
                driver_id,
            },
            InputOwnershipEffect::OwnershipChanged {
                generation: session,
                state: InputOwnershipState::Releasing,
            },
        ]
    );
    assert!(!escape_effects
        .iter()
        .any(|effect| matches!(effect, InputOwnershipEffect::ForwardInput { .. })));

    finish_release(&mut reducer, session, driver_id, reset_id);
    assert_eq!(reducer.state(), InputOwnershipState::Local);
    assert_eq!(reducer.active_generation(), None);
}

#[test]
fn disconnect_from_remote_emits_reset_and_release_exactly_once() {
    let session = generation(11);
    let mut reducer = ScInputOwnership::new(InputOwnershipConfig::default());
    let driver_id = make_remote(&mut reducer, session);

    let first = effects(reducer.apply(InputOwnershipEvent::ConnectionLost {
        generation: session,
    }));
    let reset_id = emitted_reset_id(&first);
    let duplicate = effects(reducer.apply(InputOwnershipEvent::ConnectionLost {
        generation: session,
    }));
    let late_failure = effects(reducer.apply(InputOwnershipEvent::DriverFailed {
        generation: session,
        driver_id,
    }));
    let all = first
        .iter()
        .chain(duplicate.iter())
        .chain(late_failure.iter())
        .copied()
        .collect::<Vec<_>>();

    assert_eq!(
        all.iter()
            .filter(|effect| matches!(effect, InputOwnershipEffect::SendRemoteReset { .. }))
            .count(),
        1
    );
    assert_eq!(
        all.iter()
            .filter(|effect| matches!(effect, InputOwnershipEffect::ReleaseDriver { .. }))
            .count(),
        1
    );
    assert_eq!(
        effects(reducer.apply(InputOwnershipEvent::DriverReleased {
            generation: session,
            driver_id,
        })),
        vec![InputOwnershipEffect::OwnershipChanged {
            generation: session,
            state: InputOwnershipState::Local,
        }]
    );
    assert!(
        effects(reducer.apply(InputOwnershipEvent::ResetSendSettled {
            generation: session,
            reset_id,
            outcome: ResetSendOutcome::TransportUnavailable,
        }))
        .is_empty()
    );
}

#[test]
fn driver_failure_while_arming_releases_driver_without_remote_reset() {
    let session = generation(13);
    let mut reducer = ScInputOwnership::new(InputOwnershipConfig::default());
    let driver_id = begin(&mut reducer, session);

    let emitted = effects(reducer.apply(InputOwnershipEvent::DriverFailed {
        generation: session,
        driver_id,
    }));
    assert_eq!(
        emitted,
        vec![
            InputOwnershipEffect::ReleaseDriver {
                generation: session,
                driver_id,
            },
            InputOwnershipEffect::OwnershipChanged {
                generation: session,
                state: InputOwnershipState::Releasing,
            },
            InputOwnershipEffect::Fatal {
                generation: Some(session),
                reason: InputOwnershipFatalReason::DriverFailed,
            },
        ]
    );
    assert!(!emitted
        .iter()
        .any(|effect| matches!(effect, InputOwnershipEffect::SendRemoteReset { .. })));
    assert!(effects(reducer.apply(InputOwnershipEvent::DriverFailed {
        generation: session,
        driver_id,
    }))
    .is_empty());
    assert!(
        effects(reducer.apply(InputOwnershipEvent::ResetSendSettled {
            generation: session,
            reset_id: reset_id(2),
            outcome: ResetSendOutcome::TransportUnavailable,
        }))
        .is_empty()
    );
    assert_eq!(
        effects(reducer.apply(InputOwnershipEvent::DriverReleased {
            generation: session,
            driver_id,
        })),
        vec![InputOwnershipEffect::OwnershipChanged {
            generation: session,
            state: InputOwnershipState::Local,
        }]
    );
}

#[test]
fn driver_failure_while_remote_emits_one_reset_release_and_fatal() {
    let session = generation(15);
    let mut reducer = ScInputOwnership::new(InputOwnershipConfig::default());
    let driver_id = make_remote(&mut reducer, session);

    let emitted = effects(reducer.apply(InputOwnershipEvent::DriverFailed {
        generation: session,
        driver_id,
    }));
    let reset_id = emitted_reset_id(&emitted);
    assert_eq!(
        emitted,
        vec![
            InputOwnershipEffect::SendRemoteReset {
                generation: session,
                reset_id,
            },
            InputOwnershipEffect::ReleaseDriver {
                generation: session,
                driver_id,
            },
            InputOwnershipEffect::OwnershipChanged {
                generation: session,
                state: InputOwnershipState::Releasing,
            },
            InputOwnershipEffect::Fatal {
                generation: Some(session),
                reason: InputOwnershipFatalReason::DriverFailed,
            },
        ]
    );
    assert!(effects(reducer.apply(InputOwnershipEvent::DriverFailed {
        generation: session,
        driver_id,
    }))
    .is_empty());
}

#[test]
fn reset_send_settlement_and_driver_release_are_order_independent_and_duplicate_safe() {
    let session = generation(17);
    let mut reducer = ScInputOwnership::new(InputOwnershipConfig::default());
    let driver_id = make_remote(&mut reducer, session);
    let release_effects = effects(reducer.apply(InputOwnershipEvent::ReleaseRequested {
        generation: session,
    }));
    assert_eq!(release_effects.len(), 3);
    let reset_id = emitted_reset_id(&release_effects);

    assert!(effects(reducer.apply(InputOwnershipEvent::DriverReleased {
        generation: session,
        driver_id,
    }))
    .is_empty());
    assert!(effects(reducer.apply(InputOwnershipEvent::DriverReleased {
        generation: session,
        driver_id,
    }))
    .is_empty());
    assert_eq!(
        effects(reducer.apply(InputOwnershipEvent::ResetSendSettled {
            generation: session,
            reset_id,
            outcome: ResetSendOutcome::Sent,
        })),
        vec![InputOwnershipEffect::OwnershipChanged {
            generation: session,
            state: InputOwnershipState::Local,
        }]
    );
    assert!(
        effects(reducer.apply(InputOwnershipEvent::ResetSendSettled {
            generation: session,
            reset_id,
            outcome: ResetSendOutcome::Sent,
        }))
        .is_empty()
    );
}

#[test]
fn transport_unavailable_settlement_also_completes_local_release() {
    let session = generation(18);
    let mut reducer = ScInputOwnership::new(InputOwnershipConfig::default());
    let driver_id = make_remote(&mut reducer, session);
    let release_effects = effects(reducer.apply(InputOwnershipEvent::EscapeGesture {
        generation: session,
    }));
    let reset_id = emitted_reset_id(&release_effects);

    assert!(
        effects(reducer.apply(InputOwnershipEvent::ResetSendSettled {
            generation: session,
            reset_id,
            outcome: ResetSendOutcome::TransportUnavailable,
        }))
        .is_empty()
    );
    assert_eq!(
        effects(reducer.apply(InputOwnershipEvent::DriverReleased {
            generation: session,
            driver_id,
        })),
        vec![InputOwnershipEffect::OwnershipChanged {
            generation: session,
            state: InputOwnershipState::Local,
        }]
    );
}

#[test]
fn old_generation_callbacks_cannot_mutate_a_new_session() {
    let old_session = generation(19);
    let new_session = generation(20);
    let mut reducer = ScInputOwnership::new(InputOwnershipConfig::default());
    let old_driver = make_remote(&mut reducer, old_session);
    let release_effects = effects(reducer.apply(InputOwnershipEvent::ReleaseRequested {
        generation: old_session,
    }));
    assert_eq!(release_effects.len(), 3);
    let old_reset = emitted_reset_id(&release_effects);
    finish_release(&mut reducer, old_session, old_driver, old_reset);

    let new_driver = begin(&mut reducer, new_session);
    assert!(effects(reducer.apply(InputOwnershipEvent::DriverReady {
        generation: old_session,
        driver_id: old_driver,
    }))
    .is_empty());
    assert!(
        effects(reducer.apply(InputOwnershipEvent::ResetSendSettled {
            generation: old_session,
            reset_id: old_reset,
            outcome: ResetSendOutcome::Sent,
        }))
        .is_empty()
    );
    assert_eq!(reducer.state(), InputOwnershipState::Arming);
    assert_eq!(reducer.active_generation(), Some(new_session));
    assert_eq!(
        effects(reducer.apply(InputOwnershipEvent::DriverReady {
            generation: new_session,
            driver_id: new_driver,
        })),
        vec![InputOwnershipEffect::OwnershipChanged {
            generation: new_session,
            state: InputOwnershipState::Remote,
        }]
    );
}

#[test]
fn action_id_space_exhaustion_fails_before_installing_another_driver() {
    let config = InputOwnershipConfig::new(u64::MAX - 1).expect("two ids remain");
    let mut reducer = ScInputOwnership::new(config);
    let first_session = generation(23);
    let issued_driver_id = begin(&mut reducer, first_session);
    assert_eq!(issued_driver_id, driver_id(u64::MAX - 1));
    assert_eq!(
        effects(reducer.apply(InputOwnershipEvent::ReleaseRequested {
            generation: first_session,
        }))
        .len(),
        2
    );
    assert_eq!(
        effects(reducer.apply(InputOwnershipEvent::DriverReleased {
            generation: first_session,
            driver_id: issued_driver_id,
        })),
        vec![InputOwnershipEffect::OwnershipChanged {
            generation: first_session,
            state: InputOwnershipState::Local,
        }]
    );

    let second_session = generation(24);
    assert_eq!(
        effects(reducer.apply(InputOwnershipEvent::Begin {
            generation: second_session,
        })),
        vec![InputOwnershipEffect::Fatal {
            generation: Some(second_session),
            reason: InputOwnershipFatalReason::ActionIdExhausted,
        }]
    );
    assert!(effects(reducer.apply(InputOwnershipEvent::Begin {
        generation: second_session,
    }))
    .is_empty());
    assert_eq!(reducer.state(), InputOwnershipState::Local);
}

#[test]
fn input_sequence_wrap_fails_closed_with_one_cleanup_transaction() {
    let session = generation(29);
    let mut reducer = ScInputOwnership::new(InputOwnershipConfig::default());
    let driver_id = make_remote(&mut reducer, session);
    assert_eq!(
        effects(reducer.apply(InputOwnershipEvent::InputKeyOrPointer {
            generation: session,
            sequence: sequence(u64::MAX),
            kind: InputKind::Key,
        }))
        .len(),
        1
    );
    assert!(
        effects(reducer.apply(InputOwnershipEvent::InputKeyOrPointer {
            generation: session,
            sequence: sequence(u64::MAX),
            kind: InputKind::Key,
        }))
        .is_empty()
    );

    let wrapped = effects(reducer.apply(InputOwnershipEvent::InputKeyOrPointer {
        generation: session,
        sequence: sequence(1),
        kind: InputKind::Pointer,
    }));
    let reset_id = emitted_reset_id(&wrapped);
    assert_eq!(
        wrapped,
        vec![
            InputOwnershipEffect::SendRemoteReset {
                generation: session,
                reset_id,
            },
            InputOwnershipEffect::ReleaseDriver {
                generation: session,
                driver_id,
            },
            InputOwnershipEffect::OwnershipChanged {
                generation: session,
                state: InputOwnershipState::Releasing,
            },
            InputOwnershipEffect::Fatal {
                generation: Some(session),
                reason: InputOwnershipFatalReason::InputSequenceExhausted,
            },
        ]
    );
}

#[test]
fn randomized_semantic_events_preserve_bounds_and_cleanup_uniqueness() {
    let mut reducer = ScInputOwnership::new(InputOwnershipConfig::default());
    let mut seed = 0xd1b5_4a32_d192_ed03_u64;
    let mut reset_effects = HashSet::<(u64, u64)>::new();
    let mut release_effects = HashSet::<(u64, u64)>::new();

    let result = catch_unwind(AssertUnwindSafe(|| {
        for _ in 0..50_000 {
            seed ^= seed << 7;
            seed ^= seed >> 9;
            seed ^= seed << 8;
            let event_generation = generation((seed % 64) + 1);
            let event_driver = driver_id(((seed >> 6) % 256) + 1);
            let event_reset = reset_id(((seed >> 14) % 256) + 1);
            let event_sequence = if seed & 0x8000_0000 == 0 {
                sequence(((seed >> 22) % 1024) + 1)
            } else {
                sequence(u64::MAX)
            };
            let event = match (seed >> 31) % 9 {
                0 => InputOwnershipEvent::Begin {
                    generation: event_generation,
                },
                1 => InputOwnershipEvent::DriverReady {
                    generation: event_generation,
                    driver_id: event_driver,
                },
                2 => InputOwnershipEvent::DriverFailed {
                    generation: event_generation,
                    driver_id: event_driver,
                },
                3 => InputOwnershipEvent::InputKeyOrPointer {
                    generation: event_generation,
                    sequence: event_sequence,
                    kind: if seed & 1 == 0 {
                        InputKind::Key
                    } else {
                        InputKind::Pointer
                    },
                },
                4 => InputOwnershipEvent::EscapeGesture {
                    generation: event_generation,
                },
                5 => InputOwnershipEvent::ReleaseRequested {
                    generation: event_generation,
                },
                6 => InputOwnershipEvent::ConnectionLost {
                    generation: event_generation,
                },
                7 => InputOwnershipEvent::DriverReleased {
                    generation: event_generation,
                    driver_id: event_driver,
                },
                _ => InputOwnershipEvent::ResetSendSettled {
                    generation: event_generation,
                    reset_id: event_reset,
                    outcome: if seed & 2 == 0 {
                        ResetSendOutcome::Sent
                    } else {
                        ResetSendOutcome::TransportUnavailable
                    },
                },
            };
            let is_escape = matches!(event, InputOwnershipEvent::EscapeGesture { .. });
            let emitted = reducer.apply(event);
            assert!(emitted.len() <= MAX_INPUT_OWNERSHIP_EFFECTS);
            assert!(reducer.invariants_hold());
            if is_escape {
                assert!(!emitted
                    .iter()
                    .any(|effect| matches!(effect, InputOwnershipEffect::ForwardInput { .. })));
            }
            for effect in emitted.iter() {
                match effect {
                    InputOwnershipEffect::SendRemoteReset {
                        generation,
                        reset_id,
                    } => assert!(reset_effects.insert((generation.get(), reset_id.get()))),
                    InputOwnershipEffect::ReleaseDriver {
                        generation,
                        driver_id,
                    } => assert!(release_effects.insert((generation.get(), driver_id.get()))),
                    _ => {}
                }
            }
        }
    }));

    assert!(result.is_ok());
}
