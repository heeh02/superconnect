use std::collections::HashSet;
use std::panic::{catch_unwind, AssertUnwindSafe};

use superconnect_core::media_ledger::{SourceFrameId, StreamGeneration};
use superconnect_core::media_recovery::{
    AnchorBarrier, MediaRecoveryConfig, MediaRecoveryConfigError, MediaRecoveryEffect,
    MediaRecoveryEvent, MediaRecoveryFallbackReason, MediaRecoveryState, RecoveryId,
    RecoveryTimerId, ScMediaRecovery, MAX_ANCHOR_ATTEMPTS, MAX_MEDIA_RECOVERY_EFFECTS,
};

fn generation(value: u64) -> StreamGeneration {
    let value = StreamGeneration::new(value);
    assert_ne!(value, StreamGeneration::INVALID);
    value
}

fn recovery_id(value: u64) -> RecoveryId {
    RecoveryId::new(value).expect("test recovery id is non-zero")
}

fn source_id(value: u64) -> SourceFrameId {
    let value = SourceFrameId::new(value);
    assert_ne!(value, SourceFrameId::INVALID);
    value
}

fn timer_id(value: u64) -> RecoveryTimerId {
    RecoveryTimerId::new(value).expect("test timer id is non-zero")
}

fn effects(
    batch: superconnect_core::media_recovery::MediaRecoveryEffects,
) -> Vec<MediaRecoveryEffect> {
    batch.iter().copied().collect()
}

fn config(barrier: AnchorBarrier, attempts: u8) -> MediaRecoveryConfig {
    MediaRecoveryConfig::new(barrier, attempts, 1, 1).expect("test configuration is valid")
}

fn reducer(config: MediaRecoveryConfig, stream: StreamGeneration) -> ScMediaRecovery {
    ScMediaRecovery::new(config, stream).expect("test stream generation is valid")
}

fn begin_loss(
    recovery: &mut ScMediaRecovery,
    stream: StreamGeneration,
) -> (RecoveryId, RecoveryTimerId) {
    let emitted = effects(recovery.apply(MediaRecoveryEvent::LossDetected { generation: stream }));
    match emitted.as_slice() {
        [MediaRecoveryEffect::PauseAuxiliary {
            generation,
            recovery_id,
        }, MediaRecoveryEffect::RequestReliableAnchor {
            generation: request_generation,
            recovery_id: request_recovery,
            attempt: 1,
        }, MediaRecoveryEffect::ArmTimeout {
            generation: timer_generation,
            recovery_id: timer_recovery,
            timer_id,
            attempt: 1,
        }] if *generation == stream
            && *request_generation == stream
            && *timer_generation == stream
            && recovery_id == request_recovery
            && recovery_id == timer_recovery =>
        {
            (*recovery_id, *timer_id)
        }
        other => panic!("expected one bounded recovery start, got {other:?}"),
    }
}

fn prepare_and_submit(
    recovery: &mut ScMediaRecovery,
    stream: StreamGeneration,
    recovery_id: RecoveryId,
    source_frame_id: SourceFrameId,
) {
    assert_eq!(
        effects(recovery.apply(MediaRecoveryEvent::AnchorPrepared {
            generation: stream,
            recovery_id,
            source_frame_id,
        })),
        vec![MediaRecoveryEffect::SubmitReliableAnchor {
            generation: stream,
            recovery_id,
            source_frame_id,
        }]
    );
    let submitted = effects(recovery.apply(MediaRecoveryEvent::LocalSubmitted {
        generation: stream,
        recovery_id,
        source_frame_id,
    }));
    assert!(submitted.is_empty());
    assert!(!submitted
        .iter()
        .any(|effect| matches!(effect, MediaRecoveryEffect::ResumeAuxiliary { .. })));
    assert_eq!(
        recovery.snapshot().state,
        MediaRecoveryState::AwaitingReceiverAcceptance
    );
}

#[test]
fn ids_and_configuration_fail_closed_at_fixed_bounds() {
    assert_eq!(StreamGeneration::new(0), StreamGeneration::INVALID);
    assert_eq!(RecoveryId::new(0), None);
    assert_eq!(SourceFrameId::new(0), SourceFrameId::INVALID);
    assert_eq!(RecoveryTimerId::new(0), None);
    assert_eq!(
        MediaRecoveryConfig::new(AnchorBarrier::ReceiverAcceptance, 0, 1, 1),
        Err(MediaRecoveryConfigError::InvalidAttemptLimit)
    );
    assert_eq!(
        MediaRecoveryConfig::new(
            AnchorBarrier::ReceiverAcceptance,
            MAX_ANCHOR_ATTEMPTS + 1,
            1,
            1,
        ),
        Err(MediaRecoveryConfigError::InvalidAttemptLimit)
    );
    assert_eq!(
        MediaRecoveryConfig::new(AnchorBarrier::ReceiverAcceptance, 1, 0, 1),
        Err(MediaRecoveryConfigError::InvalidRecoveryIdSeed)
    );
    assert_eq!(
        MediaRecoveryConfig::new(AnchorBarrier::ReceiverAcceptance, 1, 1, 0),
        Err(MediaRecoveryConfigError::InvalidTimerIdSeed)
    );
    assert_eq!(
        ScMediaRecovery::new(
            config(AnchorBarrier::ReceiverAcceptance, 1),
            StreamGeneration::INVALID,
        ),
        Err(MediaRecoveryConfigError::InvalidStreamGeneration)
    );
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

    <ScMediaRecovery as AmbiguousIfCopy<_>>::marker();
    <ScMediaRecovery as AmbiguousIfClone<_>>::marker();
}

#[test]
fn local_submission_never_crosses_the_receiver_acceptance_barrier() {
    let stream = generation(5);
    let mut recovery = reducer(config(AnchorBarrier::ReceiverAcceptance, 3), stream);
    let (recovery_id, timer_id) = begin_loss(&mut recovery, stream);
    let source_frame_id = source_id(101);

    assert_eq!(
        effects(recovery.apply(MediaRecoveryEvent::AnchorPrepared {
            generation: stream,
            recovery_id,
            source_frame_id,
        })),
        vec![MediaRecoveryEffect::SubmitReliableAnchor {
            generation: stream,
            recovery_id,
            source_frame_id,
        }]
    );
    let local_completion = effects(recovery.apply(MediaRecoveryEvent::LocalSubmitted {
        generation: stream,
        recovery_id,
        source_frame_id,
    }));
    assert!(local_completion.is_empty());
    assert_eq!(
        recovery.snapshot().state,
        MediaRecoveryState::AwaitingReceiverAcceptance
    );

    for mismatched in [
        MediaRecoveryEvent::ReceiverAccepted {
            generation: stream,
            recovery_id: RecoveryId::new(2).expect("mismatched id is non-zero"),
            source_frame_id,
        },
        MediaRecoveryEvent::ReceiverAccepted {
            generation: stream,
            recovery_id,
            source_frame_id: source_id(102),
        },
        MediaRecoveryEvent::ReceiverAccepted {
            generation: stream,
            recovery_id,
            source_frame_id: SourceFrameId::INVALID,
        },
    ] {
        assert!(effects(recovery.apply(mismatched)).is_empty());
    }

    assert_eq!(
        effects(recovery.apply(MediaRecoveryEvent::ReceiverAccepted {
            generation: stream,
            recovery_id,
            source_frame_id,
        })),
        vec![
            MediaRecoveryEffect::CancelTimeout {
                generation: stream,
                recovery_id,
                timer_id,
            },
            MediaRecoveryEffect::ResumeAuxiliary {
                generation: stream,
                recovery_id,
                source_frame_id,
            },
            MediaRecoveryEffect::NotifyRecovered {
                generation: stream,
                recovery_id,
                source_frame_id,
            },
        ]
    );
    assert_eq!(recovery.snapshot().state, MediaRecoveryState::Active);
    assert!(
        effects(recovery.apply(MediaRecoveryEvent::ReceiverAccepted {
            generation: stream,
            recovery_id,
            source_frame_id,
        }))
        .is_empty()
    );
}

#[test]
fn observations_before_anchor_identity_are_ignored_but_matching_acceptance_wins_the_race() {
    let stream = generation(7);
    let mut recovery = reducer(config(AnchorBarrier::ReceiverAcceptance, 3), stream);
    let (recovery_id, timer_id) = begin_loss(&mut recovery, stream);
    let source_frame_id = source_id(200);

    for early_source in [200, 201, 202, 203] {
        assert!(
            effects(recovery.apply(MediaRecoveryEvent::ReceiverAccepted {
                generation: stream,
                recovery_id,
                source_frame_id: source_id(early_source),
            }))
            .is_empty()
        );
    }
    assert!(effects(recovery.apply(MediaRecoveryEvent::AnchorPrepared {
        generation: stream,
        recovery_id,
        source_frame_id: SourceFrameId::INVALID,
    }))
    .is_empty());
    assert_eq!(
        recovery.snapshot().state,
        MediaRecoveryState::AnchorRequested
    );

    assert_eq!(
        effects(recovery.apply(MediaRecoveryEvent::AnchorPrepared {
            generation: stream,
            recovery_id,
            source_frame_id,
        })),
        vec![MediaRecoveryEffect::SubmitReliableAnchor {
            generation: stream,
            recovery_id,
            source_frame_id,
        }]
    );
    assert_eq!(
        effects(recovery.apply(MediaRecoveryEvent::ReceiverAccepted {
            generation: stream,
            recovery_id,
            source_frame_id,
        })),
        vec![
            MediaRecoveryEffect::CancelTimeout {
                generation: stream,
                recovery_id,
                timer_id,
            },
            MediaRecoveryEffect::ResumeAuxiliary {
                generation: stream,
                recovery_id,
                source_frame_id,
            },
            MediaRecoveryEffect::NotifyRecovered {
                generation: stream,
                recovery_id,
                source_frame_id,
            },
        ]
    );
    assert_eq!(recovery.snapshot().state, MediaRecoveryState::Active);
    assert!(effects(recovery.apply(MediaRecoveryEvent::LocalSubmitted {
        generation: stream,
        recovery_id,
        source_frame_id,
    }))
    .is_empty());
}

#[test]
fn strict_barrier_records_early_acceptance_but_waits_for_matching_receiver_output() {
    let stream = generation(9);
    let mut recovery = reducer(config(AnchorBarrier::ReceiverOutput, 2), stream);
    let (recovery_id, timer_id) = begin_loss(&mut recovery, stream);
    let source_frame_id = source_id(301);
    assert_eq!(
        effects(recovery.apply(MediaRecoveryEvent::AnchorPrepared {
            generation: stream,
            recovery_id,
            source_frame_id,
        })),
        vec![MediaRecoveryEffect::SubmitReliableAnchor {
            generation: stream,
            recovery_id,
            source_frame_id,
        }]
    );
    assert!(
        effects(recovery.apply(MediaRecoveryEvent::ReceiverAccepted {
            generation: stream,
            recovery_id,
            source_frame_id,
        }))
        .is_empty()
    );
    assert!(effects(recovery.apply(MediaRecoveryEvent::LocalSubmitted {
        generation: stream,
        recovery_id,
        source_frame_id,
    }))
    .is_empty());
    assert_eq!(
        recovery.snapshot().state,
        MediaRecoveryState::AwaitingAnchorOutput
    );
    assert!(!recovery.snapshot().auxiliary_active);

    assert_eq!(
        effects(recovery.apply(MediaRecoveryEvent::ReceiverOutput {
            generation: stream,
            recovery_id,
            source_frame_id,
        })),
        vec![
            MediaRecoveryEffect::CancelTimeout {
                generation: stream,
                recovery_id,
                timer_id,
            },
            MediaRecoveryEffect::ResumeAuxiliary {
                generation: stream,
                recovery_id,
                source_frame_id,
            },
            MediaRecoveryEffect::NotifyRecovered {
                generation: stream,
                recovery_id,
                source_frame_id,
            },
        ]
    );
}

#[test]
fn matching_receiver_output_is_a_complete_barrier_before_local_completion() {
    let stream = generation(10);
    let mut recovery = reducer(config(AnchorBarrier::ReceiverOutput, 2), stream);
    let (recovery_id, timer_id) = begin_loss(&mut recovery, stream);
    let source_frame_id = source_id(302);
    assert_eq!(
        effects(recovery.apply(MediaRecoveryEvent::AnchorPrepared {
            generation: stream,
            recovery_id,
            source_frame_id,
        })),
        vec![MediaRecoveryEffect::SubmitReliableAnchor {
            generation: stream,
            recovery_id,
            source_frame_id,
        }]
    );
    assert!(effects(recovery.apply(MediaRecoveryEvent::ReceiverOutput {
        generation: stream,
        recovery_id,
        source_frame_id: SourceFrameId::INVALID,
    }))
    .is_empty());

    assert_eq!(
        effects(recovery.apply(MediaRecoveryEvent::ReceiverOutput {
            generation: stream,
            recovery_id,
            source_frame_id,
        })),
        vec![
            MediaRecoveryEffect::CancelTimeout {
                generation: stream,
                recovery_id,
                timer_id,
            },
            MediaRecoveryEffect::ResumeAuxiliary {
                generation: stream,
                recovery_id,
                source_frame_id,
            },
            MediaRecoveryEffect::NotifyRecovered {
                generation: stream,
                recovery_id,
                source_frame_id,
            },
        ]
    );
    assert_eq!(recovery.snapshot().state, MediaRecoveryState::Active);
    assert!(effects(recovery.apply(MediaRecoveryEvent::LocalSubmitted {
        generation: stream,
        recovery_id,
        source_frame_id,
    }))
    .is_empty());
}

#[test]
fn repeated_loss_is_merged_without_repeated_anchor_requests() {
    let stream = generation(11);
    let mut recovery = reducer(config(AnchorBarrier::ReceiverAcceptance, 3), stream);
    let initial = effects(recovery.apply(MediaRecoveryEvent::LossDetected { generation: stream }));
    let mut all = initial.clone();
    for _ in 0..32 {
        all.extend(effects(
            recovery.apply(MediaRecoveryEvent::LossDetected { generation: stream }),
        ));
    }
    assert_eq!(
        all.iter()
            .filter(|effect| matches!(effect, MediaRecoveryEffect::PauseAuxiliary { .. }))
            .count(),
        1
    );
    assert_eq!(
        all.iter()
            .filter(|effect| matches!(effect, MediaRecoveryEffect::RequestReliableAnchor { .. }))
            .count(),
        1
    );
}

#[test]
fn timeout_retries_are_bounded_then_fallback_is_reliable() {
    let stream = generation(13);
    let mut recovery = reducer(config(AnchorBarrier::ReceiverAcceptance, 2), stream);
    let (recovery_id, first_timer) = begin_loss(&mut recovery, stream);
    let retry = effects(recovery.apply(MediaRecoveryEvent::Timeout {
        generation: stream,
        recovery_id,
        timer_id: first_timer,
    }));
    let second_timer = match retry.as_slice() {
        [MediaRecoveryEffect::RequestReliableAnchor {
            generation,
            recovery_id: request_id,
            attempt: 2,
        }, MediaRecoveryEffect::ArmTimeout {
            generation: timer_generation,
            recovery_id: timer_recovery,
            timer_id,
            attempt: 2,
        }] if *generation == stream
            && *timer_generation == stream
            && *request_id == recovery_id
            && *timer_recovery == recovery_id =>
        {
            *timer_id
        }
        other => panic!("expected bounded retry, got {other:?}"),
    };
    assert!(effects(recovery.apply(MediaRecoveryEvent::Timeout {
        generation: stream,
        recovery_id,
        timer_id: first_timer,
    }))
    .is_empty());
    assert_eq!(
        effects(recovery.apply(MediaRecoveryEvent::Timeout {
            generation: stream,
            recovery_id,
            timer_id: second_timer,
        })),
        vec![MediaRecoveryEffect::FallbackReliable {
            generation: stream,
            recovery_id: Some(recovery_id),
            reason: MediaRecoveryFallbackReason::AttemptsExhausted,
        }]
    );
    assert_eq!(
        recovery.snapshot().state,
        MediaRecoveryState::FallbackReliable
    );
    assert!(!recovery.snapshot().auxiliary_active);
}

#[test]
fn timer_identifier_exhaustion_falls_back_without_an_unbounded_retry() {
    let stream = generation(15);
    let config =
        MediaRecoveryConfig::new(AnchorBarrier::ReceiverAcceptance, 2, 1, u64::MAX).unwrap();
    let mut recovery = reducer(config, stream);
    let (recovery_id, issued_timer_id) = begin_loss(&mut recovery, stream);
    assert_eq!(issued_timer_id, timer_id(u64::MAX));

    assert_eq!(
        effects(recovery.apply(MediaRecoveryEvent::Timeout {
            generation: stream,
            recovery_id,
            timer_id: issued_timer_id,
        })),
        vec![MediaRecoveryEffect::FallbackReliable {
            generation: stream,
            recovery_id: Some(recovery_id),
            reason: MediaRecoveryFallbackReason::IdentifierExhausted,
        }]
    );
}

#[test]
fn generation_reset_invalidates_every_old_transaction_observation() {
    let old_stream = generation(17);
    let new_stream = generation(18);
    let mut recovery = reducer(config(AnchorBarrier::ReceiverAcceptance, 3), old_stream);
    let (recovery_id, timer_id) = begin_loss(&mut recovery, old_stream);
    let source_frame_id = source_id(401);
    prepare_and_submit(&mut recovery, old_stream, recovery_id, source_frame_id);

    assert_eq!(
        effects(recovery.apply(MediaRecoveryEvent::StreamGenerationChanged {
            generation: new_stream,
        })),
        vec![MediaRecoveryEffect::CancelTimeout {
            generation: old_stream,
            recovery_id,
            timer_id,
        }]
    );
    assert_eq!(recovery.snapshot().generation, new_stream);
    assert_eq!(recovery.snapshot().state, MediaRecoveryState::Active);

    for stale in [
        MediaRecoveryEvent::ReceiverAccepted {
            generation: old_stream,
            recovery_id,
            source_frame_id,
        },
        MediaRecoveryEvent::ReceiverOutput {
            generation: old_stream,
            recovery_id,
            source_frame_id,
        },
        MediaRecoveryEvent::Timeout {
            generation: old_stream,
            recovery_id,
            timer_id,
        },
    ] {
        assert!(effects(recovery.apply(stale)).is_empty());
    }
    assert_eq!(recovery.snapshot().state, MediaRecoveryState::Active);
}

#[test]
fn route_unavailable_moves_directly_to_reliable_fallback() {
    let stream = generation(21);
    let mut recovery = reducer(config(AnchorBarrier::ReceiverAcceptance, 3), stream);
    assert_eq!(
        effects(recovery.apply(MediaRecoveryEvent::RouteUnavailable { generation: stream })),
        vec![MediaRecoveryEffect::FallbackReliable {
            generation: stream,
            recovery_id: None,
            reason: MediaRecoveryFallbackReason::RouteUnavailable,
        }]
    );
    assert_eq!(
        recovery.snapshot().state,
        MediaRecoveryState::FallbackReliable
    );
    assert!(
        effects(recovery.apply(MediaRecoveryEvent::LossDetected { generation: stream })).is_empty()
    );
}

#[test]
fn randomized_events_preserve_transaction_and_barrier_invariants() {
    let mut recovery = reducer(
        config(AnchorBarrier::ReceiverOutput, MAX_ANCHOR_ATTEMPTS),
        generation(1),
    );
    let mut seed = 0xa076_1d64_78bd_642f_u64;
    let mut paused = HashSet::<(u64, u64)>::new();
    let mut requested = HashSet::<(u64, u64, u8)>::new();

    let result = catch_unwind(AssertUnwindSafe(|| {
        for _ in 0..50_000 {
            seed ^= seed << 7;
            seed ^= seed >> 9;
            seed ^= seed << 8;
            let snapshot = recovery.snapshot();
            let current_generation = snapshot.generation;
            let current_recovery = snapshot
                .recovery_id
                .unwrap_or(recovery_id(((seed >> 8) % 512) + 1));
            let current_source = snapshot
                .source_frame_id
                .unwrap_or(source_id(((seed >> 20) % 4096) + 1));
            let current_timer = snapshot
                .timer_id
                .unwrap_or(timer_id(((seed >> 32) % 512) + 1));
            let event = match seed % 8 {
                0 => MediaRecoveryEvent::LossDetected {
                    generation: current_generation,
                },
                1 => MediaRecoveryEvent::AnchorPrepared {
                    generation: current_generation,
                    recovery_id: current_recovery,
                    source_frame_id: current_source,
                },
                2 => MediaRecoveryEvent::LocalSubmitted {
                    generation: current_generation,
                    recovery_id: current_recovery,
                    source_frame_id: current_source,
                },
                3 => MediaRecoveryEvent::ReceiverAccepted {
                    generation: current_generation,
                    recovery_id: current_recovery,
                    source_frame_id: current_source,
                },
                4 => MediaRecoveryEvent::ReceiverOutput {
                    generation: current_generation,
                    recovery_id: current_recovery,
                    source_frame_id: current_source,
                },
                5 => MediaRecoveryEvent::Timeout {
                    generation: current_generation,
                    recovery_id: current_recovery,
                    timer_id: current_timer,
                },
                6 => {
                    let next = current_generation.get().saturating_add(1);
                    MediaRecoveryEvent::StreamGenerationChanged {
                        generation: generation(next),
                    }
                }
                _ => MediaRecoveryEvent::RouteUnavailable {
                    generation: current_generation,
                },
            };
            let local_submission = matches!(event, MediaRecoveryEvent::LocalSubmitted { .. });
            let emitted = recovery.apply(event);
            assert!(emitted.len() <= MAX_MEDIA_RECOVERY_EFFECTS);
            assert!(recovery.invariants_hold());
            if local_submission {
                assert!(!emitted
                    .iter()
                    .any(|effect| matches!(effect, MediaRecoveryEffect::ResumeAuxiliary { .. })));
            }
            for effect in emitted.iter() {
                match effect {
                    MediaRecoveryEffect::PauseAuxiliary {
                        generation,
                        recovery_id,
                    } => assert!(paused.insert((generation.get(), recovery_id.get()))),
                    MediaRecoveryEffect::RequestReliableAnchor {
                        generation,
                        recovery_id,
                        attempt,
                    } => {
                        assert!(requested.insert((generation.get(), recovery_id.get(), *attempt,)))
                    }
                    MediaRecoveryEffect::ResumeAuxiliary { .. } => {
                        assert!(matches!(event, MediaRecoveryEvent::ReceiverOutput { .. }))
                    }
                    _ => {}
                }
            }
        }
    }));

    assert!(result.is_ok());
}
