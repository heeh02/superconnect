use superconnect_core::media_ledger::{
    AuTerminal, AuToken, DropReason, EncodedAuFact, GenerationChange, MediaLedgerConfig,
    MediaLedgerConfigError, MediaLedgerError, MediaLedgerEvent, MediaLedgerOutcome, ScMediaLedger,
    SourceFrameId, StreamGeneration, MAX_PENDING_AUS,
};

fn generation(value: u64) -> StreamGeneration {
    StreamGeneration::new(value)
}

fn fact(stream: u64, source_frame: u64, encoded_at: u64) -> EncodedAuFact {
    EncodedAuFact {
        stream_generation: generation(stream),
        source_frame_id: SourceFrameId::new(source_frame),
        encoded_bytes: 4_096 + source_frame,
        encoded_at,
    }
}

fn pending_token(outcome: MediaLedgerOutcome) -> AuToken {
    match outcome {
        MediaLedgerOutcome::EncodedPending { token } => token,
        other => panic!("expected pending token, got {other:?}"),
    }
}

#[test]
fn reliable_submission_accounts_one_access_unit_exactly_once() {
    let mut ledger = ScMediaLedger::new(MediaLedgerConfig::new(4).unwrap(), generation(1)).unwrap();
    let encoded = fact(1, 42, 800);
    let token = pending_token(ledger.apply(MediaLedgerEvent::Encoded(encoded)).unwrap());
    assert_eq!(ledger.pending_fact(token), Some(encoded));
    let pending = ledger.snapshot();
    assert_eq!(pending.encoded, 1);
    assert_eq!(pending.pending, 1);
    assert!(pending.is_conserved());

    assert_eq!(
        ledger
            .apply(MediaLedgerEvent::Terminal {
                generation: generation(1),
                token,
                terminal: AuTerminal::ReliableSubmitted,
            })
            .unwrap(),
        MediaLedgerOutcome::TerminalRecorded {
            token,
            terminal: AuTerminal::ReliableSubmitted,
        }
    );
    let complete = ledger.snapshot();
    assert_eq!(complete.encoded, 1);
    assert_eq!(complete.reliable_submitted, 1);
    assert_eq!(complete.auxiliary_submitted, 0);
    assert_eq!(complete.dropped, 0);
    assert_eq!(complete.pending, 0);
    assert!(complete.is_conserved());
    assert!(complete.is_quiescent());
}

#[test]
fn auxiliary_submission_has_an_independent_terminal_counter() {
    let mut ledger = ScMediaLedger::new(MediaLedgerConfig::new(2).unwrap(), generation(3)).unwrap();
    let token = pending_token(
        ledger
            .apply(MediaLedgerEvent::Encoded(fact(3, 7, 100)))
            .unwrap(),
    );
    ledger
        .apply(MediaLedgerEvent::Terminal {
            generation: generation(3),
            token,
            terminal: AuTerminal::AuxiliarySubmitted,
        })
        .unwrap();
    let snapshot = ledger.snapshot();
    assert_eq!(snapshot.encoded, 1);
    assert_eq!(snapshot.auxiliary_submitted, 1);
    assert_eq!(snapshot.pending, 0);
    assert!(snapshot.is_conserved());
}

#[test]
fn every_explicit_drop_reason_is_terminal_and_diagnostic() {
    let explicit_reasons = [
        DropReason::DeadlineMissed,
        DropReason::Backpressure,
        DropReason::InvalidAccessUnit,
        DropReason::RouteUnavailable,
        DropReason::StaleProducer,
        DropReason::Superseded,
        DropReason::Policy,
    ];
    let mut ledger = ScMediaLedger::new(MediaLedgerConfig::new(8).unwrap(), generation(5)).unwrap();

    for (index, reason) in explicit_reasons.into_iter().enumerate() {
        let token = pending_token(
            ledger
                .apply(MediaLedgerEvent::Encoded(fact(
                    5,
                    index as u64,
                    1_000 + index as u64,
                )))
                .unwrap(),
        );
        ledger
            .apply(MediaLedgerEvent::Terminal {
                generation: generation(5),
                token,
                terminal: AuTerminal::Dropped(reason),
            })
            .unwrap();
        assert_eq!(ledger.dropped_for(reason), 1);
        assert!(ledger.snapshot().is_conserved());
    }

    let snapshot = ledger.snapshot();
    assert_eq!(snapshot.encoded, explicit_reasons.len() as u64);
    assert_eq!(snapshot.dropped, explicit_reasons.len() as u64);
    assert!(snapshot.is_quiescent());
}

#[test]
fn duplicate_unknown_and_stale_terminal_callbacks_are_distinct_errors() {
    let mut ledger =
        ScMediaLedger::new(MediaLedgerConfig::new(2).unwrap(), generation(10)).unwrap();
    let token = pending_token(
        ledger
            .apply(MediaLedgerEvent::Encoded(fact(10, 1, 10)))
            .unwrap(),
    );
    let terminal_event = MediaLedgerEvent::Terminal {
        generation: generation(10),
        token,
        terminal: AuTerminal::ReliableSubmitted,
    };
    ledger.apply(terminal_event).unwrap();
    assert_eq!(
        ledger.apply(MediaLedgerEvent::Terminal {
            generation: generation(10),
            token,
            terminal: AuTerminal::AuxiliarySubmitted,
        }),
        Err(MediaLedgerError::DuplicateTerminal { token })
    );
    assert_eq!(
        ledger.apply(MediaLedgerEvent::Terminal {
            generation: generation(10),
            token: AuToken::new(token.get() + 10_000),
            terminal: AuTerminal::ReliableSubmitted,
        }),
        Err(MediaLedgerError::UnknownToken {
            token: AuToken::new(token.get() + 10_000),
        })
    );
    assert_eq!(
        ledger.apply(MediaLedgerEvent::Terminal {
            generation: generation(10),
            token: AuToken::INVALID,
            terminal: AuTerminal::ReliableSubmitted,
        }),
        Err(MediaLedgerError::UnknownToken {
            token: AuToken::INVALID,
        })
    );

    ledger
        .apply(MediaLedgerEvent::GenerationChanged {
            generation: generation(11),
            cause: GenerationChange::SessionReset,
        })
        .unwrap();
    let before = ledger.snapshot();
    assert_eq!(
        ledger.apply(MediaLedgerEvent::Terminal {
            generation: generation(10),
            token,
            terminal: AuTerminal::AuxiliarySubmitted,
        }),
        Err(MediaLedgerError::StaleGeneration {
            expected: generation(11),
            received: generation(10),
        })
    );
    assert_eq!(ledger.snapshot(), before);
}

#[test]
fn full_capacity_atomically_allocates_and_drops_the_new_access_unit() {
    let mut ledger = ScMediaLedger::new(MediaLedgerConfig::new(2).unwrap(), generation(1)).unwrap();
    let first = pending_token(
        ledger
            .apply(MediaLedgerEvent::Encoded(fact(1, 1, 10)))
            .unwrap(),
    );
    let second = pending_token(
        ledger
            .apply(MediaLedgerEvent::Encoded(fact(1, 2, 20)))
            .unwrap(),
    );
    let third_outcome = ledger
        .apply(MediaLedgerEvent::Encoded(fact(1, 3, 30)))
        .unwrap();
    let third = match third_outcome {
        MediaLedgerOutcome::EncodedDropped {
            token: Some(token),
            reason: DropReason::LedgerCapacity,
        } => token,
        other => panic!("expected capacity drop, got {other:?}"),
    };
    assert!(third > second);
    let snapshot = ledger.snapshot();
    assert_eq!(snapshot.encoded, 3);
    assert_eq!(snapshot.dropped, 1);
    assert_eq!(snapshot.pending, 2);
    assert_eq!(ledger.dropped_for(DropReason::LedgerCapacity), 1);
    assert!(snapshot.is_conserved());
    assert_eq!(
        ledger.apply(MediaLedgerEvent::Terminal {
            generation: generation(1),
            token: third,
            terminal: AuTerminal::ReliableSubmitted,
        }),
        Err(MediaLedgerError::DuplicateTerminal { token: third })
    );

    for token in [first, second] {
        ledger
            .apply(MediaLedgerEvent::Terminal {
                generation: generation(1),
                token,
                terminal: AuTerminal::ReliableSubmitted,
            })
            .unwrap();
    }
    assert!(ledger.snapshot().is_quiescent());
    assert!(ledger.snapshot().is_conserved());
}

#[test]
fn reset_reconfigure_and_disconnect_flush_pending_with_exact_reasons() {
    let mut ledger = ScMediaLedger::new(MediaLedgerConfig::new(4).unwrap(), generation(1)).unwrap();
    let old_tokens: Vec<_> = [1_u64, 2]
        .into_iter()
        .map(|id| {
            pending_token(
                ledger
                    .apply(MediaLedgerEvent::Encoded(fact(1, id, id * 10)))
                    .unwrap(),
            )
        })
        .collect();
    assert_eq!(
        ledger
            .apply(MediaLedgerEvent::GenerationChanged {
                generation: generation(2),
                cause: GenerationChange::SessionReset,
            })
            .unwrap(),
        MediaLedgerOutcome::GenerationAdvanced {
            previous: generation(1),
            current: generation(2),
            dropped_pending: 2,
            reason: DropReason::SessionReset,
        }
    );
    assert_eq!(ledger.dropped_for(DropReason::SessionReset), 2);
    assert!(ledger.snapshot().is_quiescent());
    assert!(ledger.snapshot().is_conserved());
    for token in old_tokens {
        assert!(matches!(
            ledger.apply(MediaLedgerEvent::Terminal {
                generation: generation(1),
                token,
                terminal: AuTerminal::ReliableSubmitted,
            }),
            Err(MediaLedgerError::StaleGeneration { .. })
        ));
    }

    ledger
        .apply(MediaLedgerEvent::Encoded(fact(2, 3, 30)))
        .unwrap();
    ledger
        .apply(MediaLedgerEvent::GenerationChanged {
            generation: generation(3),
            cause: GenerationChange::Reconfigured,
        })
        .unwrap();
    assert_eq!(ledger.dropped_for(DropReason::Reconfigured), 1);

    ledger
        .apply(MediaLedgerEvent::Encoded(fact(3, 4, 40)))
        .unwrap();
    ledger
        .apply(MediaLedgerEvent::GenerationChanged {
            generation: generation(4),
            cause: GenerationChange::Disconnected,
        })
        .unwrap();
    assert_eq!(ledger.dropped_for(DropReason::Disconnected), 1);
    assert!(!ledger.snapshot().active);
    assert_eq!(
        ledger.apply(MediaLedgerEvent::Encoded(fact(4, 5, 50))),
        Err(MediaLedgerError::InactiveGeneration {
            generation: generation(4),
        })
    );
    assert!(ledger.snapshot().is_quiescent());
    assert!(ledger.snapshot().is_conserved());
}

#[test]
fn pending_age_is_exposed_as_supplied_fact_without_reading_a_clock() {
    let mut ledger = ScMediaLedger::new(MediaLedgerConfig::new(3).unwrap(), generation(9)).unwrap();
    let later = pending_token(
        ledger
            .apply(MediaLedgerEvent::Encoded(fact(9, 1, 900)))
            .unwrap(),
    );
    let earlier_fact = fact(9, 2, 300);
    let earlier = pending_token(
        ledger
            .apply(MediaLedgerEvent::Encoded(earlier_fact))
            .unwrap(),
    );
    assert_eq!(ledger.pending_fact(earlier), Some(earlier_fact));
    assert_eq!(ledger.snapshot().oldest_pending_encoded_at, Some(300));
    ledger
        .apply(MediaLedgerEvent::Terminal {
            generation: generation(9),
            token: earlier,
            terminal: AuTerminal::Dropped(DropReason::DeadlineMissed),
        })
        .unwrap();
    assert_eq!(ledger.snapshot().oldest_pending_encoded_at, Some(900));
    assert_eq!(ledger.pending_fact(later).unwrap().encoded_at, 900);
}

#[test]
fn identifier_exhaustion_fails_closed_as_an_accounted_drop() {
    let mut ledger =
        ScMediaLedger::with_token_seed(MediaLedgerConfig::new(2).unwrap(), generation(1), u64::MAX)
            .unwrap();
    let last_token = pending_token(
        ledger
            .apply(MediaLedgerEvent::Encoded(fact(1, 1, 10)))
            .unwrap(),
    );
    assert_eq!(last_token, AuToken::new(u64::MAX));
    assert_eq!(
        ledger
            .apply(MediaLedgerEvent::Encoded(fact(1, 2, 20)))
            .unwrap(),
        MediaLedgerOutcome::EncodedDropped {
            token: None,
            reason: DropReason::IdentifierExhausted,
        }
    );
    let snapshot = ledger.snapshot();
    assert_eq!(snapshot.encoded, 2);
    assert_eq!(snapshot.dropped, 1);
    assert_eq!(snapshot.pending, 1);
    assert!(snapshot.is_conserved());
    ledger
        .apply(MediaLedgerEvent::GenerationChanged {
            generation: generation(2),
            cause: GenerationChange::SessionReset,
        })
        .unwrap();
    assert!(ledger.snapshot().is_quiescent());
    assert!(ledger.snapshot().is_conserved());
}

#[test]
fn configuration_is_hard_bounded() {
    assert_eq!(
        MediaLedgerConfig::new(0),
        Err(MediaLedgerConfigError::ZeroPendingCapacity)
    );
    assert_eq!(
        MediaLedgerConfig::new(MAX_PENDING_AUS + 1),
        Err(MediaLedgerConfigError::PendingCapacityTooLarge {
            requested: MAX_PENDING_AUS + 1,
            maximum: MAX_PENDING_AUS,
        })
    );
    assert_eq!(
        ScMediaLedger::with_token_seed(
            MediaLedgerConfig::new(1).unwrap(),
            StreamGeneration::INVALID,
            1,
        ),
        Err(MediaLedgerConfigError::InvalidStreamGeneration)
    );
    assert_eq!(
        ScMediaLedger::with_token_seed(MediaLedgerConfig::new(1).unwrap(), generation(1), 0),
        Err(MediaLedgerConfigError::InvalidTokenSeed)
    );
}

#[test]
fn randomized_hundred_thousand_event_sequences_preserve_conservation() {
    let mut ledger =
        ScMediaLedger::new(MediaLedgerConfig::new(32).unwrap(), generation(1)).unwrap();
    let mut current_generation = 1_u64;
    let mut pending = Vec::<AuToken>::new();
    let mut completed = Vec::<AuToken>::new();
    let mut random = 0xa076_1d64_78bd_642f_u64;
    let mut active = true;

    for step in 0..100_000_u64 {
        random = random
            .wrapping_mul(2_862_933_555_777_941_757)
            .wrapping_add(3_037_000_493);
        let event = match random % 8 {
            0..=2 if active => {
                MediaLedgerEvent::Encoded(fact(current_generation, step, random.rotate_left(17)))
            }
            3 if active && !pending.is_empty() => {
                let index = (random as usize) % pending.len();
                let token = pending.swap_remove(index);
                completed.push(token);
                MediaLedgerEvent::Terminal {
                    generation: generation(current_generation),
                    token,
                    terminal: AuTerminal::ReliableSubmitted,
                }
            }
            4 if active && !pending.is_empty() => {
                let index = (random as usize) % pending.len();
                let token = pending.swap_remove(index);
                completed.push(token);
                MediaLedgerEvent::Terminal {
                    generation: generation(current_generation),
                    token,
                    terminal: AuTerminal::AuxiliarySubmitted,
                }
            }
            5 if active && !pending.is_empty() => {
                let index = (random as usize) % pending.len();
                let token = pending.swap_remove(index);
                completed.push(token);
                MediaLedgerEvent::Terminal {
                    generation: generation(current_generation),
                    token,
                    terminal: AuTerminal::Dropped(DropReason::Backpressure),
                }
            }
            6 if active && !completed.is_empty() => MediaLedgerEvent::Terminal {
                generation: generation(current_generation),
                token: completed[(random as usize) % completed.len()],
                terminal: AuTerminal::ReliableSubmitted,
            },
            _ => {
                current_generation = current_generation.saturating_add(1);
                pending.clear();
                completed.clear();
                let cause = match random % 3 {
                    0 => GenerationChange::SessionReset,
                    1 => GenerationChange::Reconfigured,
                    _ => GenerationChange::Disconnected,
                };
                active = cause != GenerationChange::Disconnected;
                MediaLedgerEvent::GenerationChanged {
                    generation: generation(current_generation),
                    cause,
                }
            }
        };

        let result = ledger.apply(event);
        if let Ok(MediaLedgerOutcome::EncodedPending { token }) = result {
            pending.push(token);
        }
        if !active {
            current_generation = current_generation.saturating_add(1);
            ledger
                .apply(MediaLedgerEvent::GenerationChanged {
                    generation: generation(current_generation),
                    cause: GenerationChange::SessionReset,
                })
                .unwrap();
            active = true;
        }
        let snapshot = ledger.snapshot();
        assert!(snapshot.is_conserved());
        assert!(snapshot.pending <= 32);
    }

    current_generation = current_generation.saturating_add(1);
    ledger
        .apply(MediaLedgerEvent::GenerationChanged {
            generation: generation(current_generation),
            cause: GenerationChange::SessionReset,
        })
        .unwrap();
    assert!(ledger.snapshot().is_quiescent());
    assert!(ledger.snapshot().is_conserved());
}
