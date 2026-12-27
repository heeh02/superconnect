use superconnect_core::media_ledger::SourceFrameId;
use superconnect_core::receiver_progress::{
    ReceiverBottleneckStage, ReceiverFatalReason, ReceiverProgressConfig,
    ReceiverProgressConfigError, ReceiverProgressEffect, ReceiverProgressEvent,
    ReceiverProgressIgnoreReason, ReceiverProgressPhase, ReceiverStage, ScReceiverProgress,
    MAX_TRACKED_RECEIVER_FRAMES,
};
use superconnect_core::SessionGeneration;

fn generation(value: u64) -> SessionGeneration {
    SessionGeneration::new(value)
}

fn frame(value: u64) -> SourceFrameId {
    SourceFrameId::new(value)
}

fn progress(capacity: usize) -> ScReceiverProgress {
    ScReceiverProgress::new(
        ReceiverProgressConfig::new(capacity).unwrap(),
        generation(1),
        100,
    )
    .unwrap()
}

fn receiver_complete(
    generation_value: u64,
    frame_value: u64,
    timestamp: u64,
    anchor: bool,
) -> ReceiverProgressEvent {
    ReceiverProgressEvent::ReceiverComplete {
        generation: generation(generation_value),
        source_frame_id: frame(frame_value),
        observed_at_us: timestamp,
        anchor,
    }
}

fn apply_complete_frame(
    progress: &mut ScReceiverProgress,
    generation_value: u64,
    frame_value: u64,
    start: u64,
    anchor: bool,
) {
    progress.apply(receiver_complete(
        generation_value,
        frame_value,
        start,
        anchor,
    ));
    progress.apply(ReceiverProgressEvent::DecoderSubmit {
        generation: generation(generation_value),
        source_frame_id: frame(frame_value),
        observed_at_us: start + 10,
    });
    progress.apply(ReceiverProgressEvent::DecoderOutput {
        generation: generation(generation_value),
        source_frame_id: frame(frame_value),
        observed_at_us: start + 30,
    });
    progress.apply(ReceiverProgressEvent::RenderCalled {
        generation: generation(generation_value),
        source_frame_id: frame(frame_value),
        observed_at_us: start + 35,
    });
    progress.apply(ReceiverProgressEvent::Presented {
        generation: generation(generation_value),
        source_frame_id: frame(frame_value),
        observed_at_us: start + 40,
    });
}

fn apply_rendered_unobservable_frame(
    progress: &mut ScReceiverProgress,
    frame_value: u64,
    start: u64,
    anchor: bool,
) {
    progress.apply(receiver_complete(1, frame_value, start, anchor));
    progress.apply(ReceiverProgressEvent::DecoderSubmit {
        generation: generation(1),
        source_frame_id: frame(frame_value),
        observed_at_us: start + 10,
    });
    progress.apply(ReceiverProgressEvent::DecoderOutput {
        generation: generation(1),
        source_frame_id: frame(frame_value),
        observed_at_us: start + 20,
    });
    progress.apply(ReceiverProgressEvent::RenderCalled {
        generation: generation(1),
        source_frame_id: frame(frame_value),
        observed_at_us: start + 30,
    });
    progress.apply(ReceiverProgressEvent::ObservationEnded {
        generation: generation(1),
        source_frame_id: frame(frame_value),
        observed_at_us: start + 31,
    });
}

#[test]
fn anchor_output_is_the_activation_barrier() {
    let config = ReceiverProgressConfig::new(8).unwrap();
    let mut progress = ScReceiverProgress::new(config, generation(7), 100).unwrap();

    progress.apply(ReceiverProgressEvent::ReceiverComplete {
        generation: generation(7),
        source_frame_id: frame(40),
        observed_at_us: 110,
        anchor: true,
    });
    progress.apply(ReceiverProgressEvent::DecoderSubmit {
        generation: generation(7),
        source_frame_id: frame(40),
        observed_at_us: 120,
    });
    assert_eq!(
        progress.snapshot(125).phase,
        ReceiverProgressPhase::AwaitingAnchor
    );

    progress.apply(ReceiverProgressEvent::DecoderOutput {
        generation: generation(7),
        source_frame_id: frame(40),
        observed_at_us: 130,
    });
    let snapshot = progress.snapshot(135);
    assert_eq!(snapshot.phase, ReceiverProgressPhase::Active);
    assert_eq!(
        snapshot.stage_counts[ReceiverStage::DecoderOutput.index()],
        1
    );
}

#[test]
fn frames_behind_a_pending_anchor_keep_their_progress_facts() {
    let mut progress = progress(4);
    progress.apply(receiver_complete(1, 1, 110, true));
    progress.apply(receiver_complete(1, 2, 115, false));
    assert_eq!(
        progress.snapshot(116).phase,
        ReceiverProgressPhase::AwaitingAnchor
    );

    // TCP can deliver the next AU while the first keyframe is still queued in the native decoder.
    // Both frames subsequently produce real completion callbacks in decode/display order.
    for id in [1, 2] {
        let start = 120 + id * 100;
        progress.apply(ReceiverProgressEvent::DecoderSubmit {
            generation: generation(1),
            source_frame_id: frame(id),
            observed_at_us: start,
        });
        progress.apply(ReceiverProgressEvent::DecoderOutput {
            generation: generation(1),
            source_frame_id: frame(id),
            observed_at_us: start + 10,
        });
        progress.apply(ReceiverProgressEvent::RenderCalled {
            generation: generation(1),
            source_frame_id: frame(id),
            observed_at_us: start + 20,
        });
        progress.apply(ReceiverProgressEvent::Presented {
            generation: generation(1),
            source_frame_id: frame(id),
            observed_at_us: start + 30,
        });
    }
    let snapshot = progress.snapshot(400);
    assert_eq!(snapshot.phase, ReceiverProgressPhase::Active);
    assert_eq!(snapshot.stage_counts, [2; 5]);
    assert_eq!(snapshot.latest_source_frame_ids, [frame(2); 5]);
}

#[test]
fn stage_snapshot_locates_a_decoder_submit_breakpoint() {
    let config = ReceiverProgressConfig::new(8).unwrap();
    let mut progress = ScReceiverProgress::new(config, generation(1), 100).unwrap();
    progress.apply(ReceiverProgressEvent::ReceiverComplete {
        generation: generation(1),
        source_frame_id: frame(1),
        observed_at_us: 120,
        anchor: true,
    });

    let snapshot = progress.snapshot(170);
    assert_eq!(
        snapshot.bottleneck.stage,
        ReceiverBottleneckStage::DecoderSubmit
    );
    assert_eq!(snapshot.bottleneck.source_frame_id, Some(frame(1)));
    assert_eq!(snapshot.bottleneck.since_us, 120);
    assert_eq!(snapshot.bottleneck.age_us, 50);
}

#[test]
fn non_anchor_frames_prove_receiver_activity_without_false_decoder_acceptance() {
    let mut progress = progress(4);
    let effect = progress.apply(receiver_complete(1, 1, 110, false));
    assert_eq!(
        effect,
        ReceiverProgressEffect::StageRecorded {
            stage: ReceiverStage::ReceiverComplete,
            source_frame_id: frame(1),
            tracked: false,
            anchor_activated: false,
        }
    );

    let rejected = progress.apply(ReceiverProgressEvent::DecoderSubmit {
        generation: generation(1),
        source_frame_id: frame(1),
        observed_at_us: 120,
    });
    assert!(matches!(
        rejected,
        ReceiverProgressEffect::Ignored {
            reason: ReceiverProgressIgnoreReason::AwaitingAnchor,
            ..
        }
    ));
    let snapshot = progress.snapshot(150);
    assert_eq!(snapshot.stage_counts, [1, 0, 0, 0, 0]);
    assert_eq!(snapshot.tracked_frames, 0);
    assert_eq!(
        snapshot.latest_source_frame_ids[ReceiverStage::ReceiverComplete.index()],
        frame(1)
    );
    assert_eq!(
        snapshot.ignored_counts[ReceiverProgressIgnoreReason::AwaitingAnchor.index()],
        1
    );
}

#[test]
fn complete_chain_exposes_latest_ids_latency_and_quiescence() {
    let mut progress = progress(4);
    apply_complete_frame(&mut progress, 1, 10, 200, true);
    let snapshot = progress.snapshot(250);
    assert_eq!(snapshot.phase, ReceiverProgressPhase::Active);
    assert_eq!(snapshot.stage_counts, [1, 1, 1, 1, 1]);
    assert_eq!(snapshot.latest_source_frame_ids, [frame(10); 5]);
    assert_eq!(snapshot.last_stage_latency_us, [10, 20, 5, 5]);
    assert_eq!(snapshot.max_stage_latency_us, [10, 20, 5, 5]);
    assert_eq!(snapshot.in_flight_frames, 0);
    assert_eq!(snapshot.bottleneck.stage, ReceiverBottleneckStage::None);
}

#[test]
fn duplicate_out_of_order_and_timestamp_regression_are_idempotent() {
    let mut progress = progress(4);
    progress.apply(receiver_complete(1, 1, 110, true));
    let before_duplicate = progress.snapshot(111);
    let duplicate = progress.apply(receiver_complete(1, 1, 111, true));
    assert_eq!(progress.snapshot(111), before_duplicate);
    let out_of_order = progress.apply(ReceiverProgressEvent::DecoderOutput {
        generation: generation(1),
        source_frame_id: frame(1),
        observed_at_us: 130,
    });
    progress.apply(ReceiverProgressEvent::DecoderSubmit {
        generation: generation(1),
        source_frame_id: frame(1),
        observed_at_us: 120,
    });
    let regression = progress.apply(ReceiverProgressEvent::DecoderOutput {
        generation: generation(1),
        source_frame_id: frame(1),
        observed_at_us: 119,
    });

    assert!(matches!(
        duplicate,
        ReceiverProgressEffect::Ignored {
            reason: ReceiverProgressIgnoreReason::Duplicate,
            ..
        }
    ));
    assert!(matches!(
        out_of_order,
        ReceiverProgressEffect::Ignored {
            reason: ReceiverProgressIgnoreReason::OutOfOrder,
            ..
        }
    ));
    assert!(matches!(
        regression,
        ReceiverProgressEffect::Ignored {
            reason: ReceiverProgressIgnoreReason::TimestampRegression,
            ..
        }
    ));
    let snapshot = progress.snapshot(140);
    assert_eq!(snapshot.stage_counts, [1, 1, 0, 0, 0]);
    assert_eq!(snapshot.latest_observed_at_us[0], 110);
    assert_eq!(snapshot.last_stage_latency_us, [10, 0, 0, 0]);
}

#[test]
fn reset_is_the_only_exit_from_fatal_and_invalidates_old_generation() {
    let mut progress = progress(4);
    progress.apply(receiver_complete(1, 1, 110, true));
    let fatal = progress.apply(ReceiverProgressEvent::Fatal {
        generation: generation(1),
        observed_at_us: 120,
        reason: ReceiverFatalReason::Decoder,
    });
    assert!(matches!(
        fatal,
        ReceiverProgressEffect::FatalLatched {
            flushed_frames: 1,
            ..
        }
    ));
    let reopen = progress.apply(ReceiverProgressEvent::AwaitingAnchor {
        generation: generation(1),
        observed_at_us: 130,
    });
    assert!(matches!(
        reopen,
        ReceiverProgressEffect::Ignored {
            reason: ReceiverProgressIgnoreReason::Fatal,
            ..
        }
    ));
    progress.apply(receiver_complete(1, 2, 140, true));
    let fatal_snapshot = progress.snapshot(150);
    assert_eq!(fatal_snapshot.phase, ReceiverProgressPhase::Fatal);
    assert_eq!(fatal_snapshot.tracked_frames, 0);
    assert_eq!(fatal_snapshot.stage_counts[0], 2);

    let reset = progress.apply(ReceiverProgressEvent::Reset {
        generation: generation(2),
        observed_at_us: 160,
    });
    assert!(matches!(
        reset,
        ReceiverProgressEffect::PhaseChanged {
            current: ReceiverProgressPhase::AwaitingAnchor,
            ..
        }
    ));
    let old = progress.apply(receiver_complete(1, 3, 170, true));
    assert!(matches!(
        old,
        ReceiverProgressEffect::Ignored {
            reason: ReceiverProgressIgnoreReason::StaleGeneration,
            ..
        }
    ));
    let snapshot = progress.snapshot(180);
    assert_eq!(snapshot.session_generation, generation(2));
    assert_eq!(snapshot.reset_count, 1);
    assert_eq!(
        snapshot.latest_source_frame_ids,
        [SourceFrameId::INVALID; 5]
    );
    assert_eq!(snapshot.stage_counts[0], 2);
}

#[test]
fn recovery_flushes_in_flight_and_requires_a_fresh_anchor_output() {
    let mut progress = progress(4);
    apply_complete_frame(&mut progress, 1, 1, 110, true);
    progress.apply(receiver_complete(1, 2, 160, false));
    let recovery = progress.apply(ReceiverProgressEvent::RecoveryStarted {
        generation: generation(1),
        observed_at_us: 170,
    });
    assert!(matches!(
        recovery,
        ReceiverProgressEffect::PhaseChanged {
            current: ReceiverProgressPhase::Recovering,
            flushed_frames: 2,
            ..
        }
    ));
    progress.apply(receiver_complete(1, 3, 180, true));
    progress.apply(ReceiverProgressEvent::DecoderSubmit {
        generation: generation(1),
        source_frame_id: frame(3),
        observed_at_us: 190,
    });
    assert_eq!(
        progress.snapshot(195).phase,
        ReceiverProgressPhase::Recovering
    );
    progress.apply(ReceiverProgressEvent::DecoderOutput {
        generation: generation(1),
        source_frame_id: frame(3),
        observed_at_us: 200,
    });
    let snapshot = progress.snapshot(210);
    assert_eq!(snapshot.phase, ReceiverProgressPhase::Active);
    assert_eq!(snapshot.recovery_count, 1);
}

#[test]
fn fixed_capacity_evicts_only_terminal_history() {
    let mut progress = progress(2);
    apply_complete_frame(&mut progress, 1, 1, 110, true);
    progress.apply(receiver_complete(1, 2, 160, false));
    progress.apply(receiver_complete(1, 3, 170, false));
    let full = progress.apply(receiver_complete(1, 4, 180, false));
    assert!(matches!(
        full,
        ReceiverProgressEffect::Ignored {
            reason: ReceiverProgressIgnoreReason::Capacity,
            ..
        }
    ));
    let snapshot = progress.snapshot(190);
    assert_eq!(snapshot.tracked_frames, 2);
    assert_eq!(snapshot.in_flight_frames, 2);
    assert_eq!(snapshot.stage_counts[0], 3);
    assert_eq!(snapshot.latest_source_frame_ids[0], frame(3));
    assert_eq!(
        snapshot.ignored_counts[ReceiverProgressIgnoreReason::Capacity.index()],
        1
    );
}

#[test]
fn observation_ended_reclaims_only_rendered_frames_without_claiming_presented() {
    let mut progress = progress(2);
    for source in 1..=96 {
        apply_rendered_unobservable_frame(&mut progress, source, 100 + source * 40, source == 1);
    }
    let snapshot = progress.snapshot(4_000);
    assert_eq!(snapshot.phase, ReceiverProgressPhase::Active);
    assert_eq!(snapshot.stage_counts, [96, 96, 96, 96, 0]);
    assert_eq!(snapshot.latest_source_frame_ids[..4], [frame(96); 4]);
    assert_eq!(snapshot.latest_source_frame_ids[4], SourceFrameId::INVALID);
    assert_eq!(snapshot.tracked_frames, 0);
    assert_eq!(snapshot.in_flight_frames, 0);
    assert_eq!(snapshot.bottleneck.stage, ReceiverBottleneckStage::None);
}

#[test]
fn observation_ended_is_ordered_timestamped_and_duplicate_idempotent() {
    let mut progress = progress(2);
    progress.apply(receiver_complete(1, 1, 110, true));
    progress.apply(ReceiverProgressEvent::DecoderSubmit {
        generation: generation(1),
        source_frame_id: frame(1),
        observed_at_us: 120,
    });
    progress.apply(ReceiverProgressEvent::DecoderOutput {
        generation: generation(1),
        source_frame_id: frame(1),
        observed_at_us: 130,
    });
    let too_early = progress.apply(ReceiverProgressEvent::ObservationEnded {
        generation: generation(1),
        source_frame_id: frame(1),
        observed_at_us: 131,
    });
    assert!(matches!(
        too_early,
        ReceiverProgressEffect::Ignored {
            reason: ReceiverProgressIgnoreReason::OutOfOrder,
            ..
        }
    ));
    progress.apply(ReceiverProgressEvent::RenderCalled {
        generation: generation(1),
        source_frame_id: frame(1),
        observed_at_us: 140,
    });
    let regressed = progress.apply(ReceiverProgressEvent::ObservationEnded {
        generation: generation(1),
        source_frame_id: frame(1),
        observed_at_us: 139,
    });
    assert!(matches!(
        regressed,
        ReceiverProgressEffect::Ignored {
            reason: ReceiverProgressIgnoreReason::TimestampRegression,
            ..
        }
    ));
    let ended = ReceiverProgressEvent::ObservationEnded {
        generation: generation(1),
        source_frame_id: frame(1),
        observed_at_us: 141,
    };
    assert_eq!(
        progress.apply(ended),
        ReceiverProgressEffect::ObservationEnded {
            source_frame_id: frame(1)
        }
    );
    let ignored_before = progress.snapshot(142).ignored_counts;
    assert!(matches!(
        progress.apply(ended),
        ReceiverProgressEffect::Ignored {
            reason: ReceiverProgressIgnoreReason::Duplicate,
            ..
        }
    ));
    assert_eq!(progress.snapshot(143).ignored_counts, ignored_before);
}

#[test]
fn configuration_and_storage_are_hard_bounded() {
    assert_eq!(
        ReceiverProgressConfig::new(0),
        Err(ReceiverProgressConfigError::ZeroTrackedCapacity)
    );
    assert!(matches!(
        ReceiverProgressConfig::new(MAX_TRACKED_RECEIVER_FRAMES + 1),
        Err(ReceiverProgressConfigError::TrackedCapacityTooLarge { .. })
    ));
    assert_eq!(
        ScReceiverProgress::new(
            ReceiverProgressConfig::new(1).unwrap(),
            SessionGeneration::INVALID,
            1,
        ),
        Err(ReceiverProgressConfigError::InvalidSessionGeneration)
    );
    assert_eq!(
        ScReceiverProgress::new(ReceiverProgressConfig::new(1).unwrap(), generation(1), 0,),
        Err(ReceiverProgressConfigError::InvalidTimestamp)
    );
    assert!(std::mem::size_of::<ScReceiverProgress>() <= 8 * 1024);
}

#[test]
fn receiver_progress_handle_is_neither_clone_nor_copy() {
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

    <ScReceiverProgress as AmbiguousIfCopy<_>>::marker();
    <ScReceiverProgress as AmbiguousIfClone<_>>::marker();
}

#[test]
fn randomized_events_preserve_bounds_counts_and_generation_isolation() {
    let mut progress = progress(8);
    let mut random = 0x9e37_79b9_7f4a_7c15_u64;
    let mut logical_time = 100_u64;
    let mut previous = progress.snapshot(logical_time);

    for _ in 0..100_000 {
        random = random
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        logical_time = logical_time.saturating_add(1 + (random & 7));
        let current_generation = previous.session_generation.get();
        let selected_generation = match (random >> 8) % 7 {
            0 if current_generation > 1 => current_generation - 1,
            1 => current_generation.saturating_add(1),
            _ => current_generation,
        };
        let source = 1 + ((random >> 16) % 96);
        let timestamp = if (random >> 24).is_multiple_of(19) {
            logical_time.saturating_sub(50)
        } else {
            logical_time
        };
        let event = match (random >> 32) % 13 {
            0 => receiver_complete(selected_generation, source, timestamp, random & 1 == 0),
            1 => ReceiverProgressEvent::DecoderSubmit {
                generation: generation(selected_generation),
                source_frame_id: frame(source),
                observed_at_us: timestamp,
            },
            2 => ReceiverProgressEvent::DecoderOutput {
                generation: generation(selected_generation),
                source_frame_id: frame(source),
                observed_at_us: timestamp,
            },
            3 => ReceiverProgressEvent::RenderCalled {
                generation: generation(selected_generation),
                source_frame_id: frame(source),
                observed_at_us: timestamp,
            },
            4 => ReceiverProgressEvent::Presented {
                generation: generation(selected_generation),
                source_frame_id: frame(source),
                observed_at_us: timestamp,
            },
            5 => ReceiverProgressEvent::ObservationEnded {
                generation: generation(selected_generation),
                source_frame_id: frame(source),
                observed_at_us: timestamp,
            },
            6 => ReceiverProgressEvent::RecoveryStarted {
                generation: generation(selected_generation),
                observed_at_us: timestamp,
            },
            7 => ReceiverProgressEvent::AwaitingAnchor {
                generation: generation(selected_generation),
                observed_at_us: timestamp,
            },
            8 => ReceiverProgressEvent::Fatal {
                generation: generation(selected_generation),
                observed_at_us: timestamp,
                reason: ReceiverFatalReason::Decoder,
            },
            9 => ReceiverProgressEvent::Reset {
                generation: generation(current_generation.saturating_add(1)),
                observed_at_us: timestamp.max(1),
            },
            10 => receiver_complete(0, source, timestamp, false),
            11 => receiver_complete(selected_generation, 0, timestamp, false),
            _ => receiver_complete(selected_generation, source, 0, false),
        };
        progress.apply(event);
        assert!(progress.invariants_hold());
        let current = progress.snapshot(logical_time);
        assert!(current.tracked_frames <= 8);
        assert!(current.in_flight_frames <= current.tracked_frames);
        assert!(current
            .stage_counts
            .iter()
            .zip(previous.stage_counts)
            .all(|(now, before)| *now >= before));
        assert!(current
            .ignored_counts
            .iter()
            .zip(previous.ignored_counts)
            .all(|(now, before)| *now >= before));
        if current.session_generation == previous.session_generation {
            assert!(current
                .latest_source_frame_ids
                .iter()
                .zip(previous.latest_source_frame_ids)
                .all(|(now, before)| *now >= before));
        }
        previous = current;
    }
}

#[test]
fn superseded_output_retires_only_matching_decodes_without_render_credit() {
    let mut progress = progress(2);
    for id in 1..=128 {
        let at = 100 + 10 * id;
        progress.apply(receiver_complete(1, id, at, id == 1));
        progress.apply(ReceiverProgressEvent::DecoderSubmit {
            generation: generation(1),
            source_frame_id: frame(id),
            observed_at_us: at + 1,
        });
        assert!(!progress.discard_decoded(generation(1), frame(id), at + 1));
        progress.apply(ReceiverProgressEvent::DecoderOutput {
            generation: generation(1),
            source_frame_id: frame(id),
            observed_at_us: at + 2,
        });
        if id > 1 {
            let before = progress.snapshot(at + 3);
            assert!(!progress.discard_decoded(generation(2), frame(id - 1), at + 3));
            assert!(!progress.discard_decoded(generation(1), frame(id), at + 1));
            assert_eq!(progress.snapshot(at + 3), before);
            assert!(progress.discard_decoded(generation(1), frame(id - 1), at + 3));
            assert!(!progress.discard_decoded(generation(1), frame(id - 1), at + 3));
        }
        let snapshot = progress.snapshot(at + 4);
        assert_eq!(snapshot.tracked_frames, 1);
        assert_eq!(snapshot.in_flight_frames, 1);
        assert_eq!(snapshot.stage_counts, [id, id, id, 0, 0]);
        assert_eq!(snapshot.bottleneck.source_frame_id, Some(frame(id)));
    }
    progress.apply(ReceiverProgressEvent::RenderCalled {
        generation: generation(1),
        source_frame_id: frame(128),
        observed_at_us: 1400,
    });
    assert!(!progress.discard_decoded(generation(1), frame(128), 1401));
    progress.apply(ReceiverProgressEvent::ObservationEnded {
        generation: generation(1),
        source_frame_id: frame(128),
        observed_at_us: 1402,
    });
    let snapshot = progress.snapshot(1403);
    assert_eq!(snapshot.tracked_frames, 0);
    assert_eq!(snapshot.stage_counts, [128, 128, 128, 1, 0]);
    assert_eq!(snapshot.phase, ReceiverProgressPhase::Active);
    assert!(progress.invariants_hold());
}
