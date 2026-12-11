use superconnect_core::source_lifecycle::*;

fn generation(value: u64) -> SourceGeneration {
    SourceGeneration::new(value)
}

#[test]
fn start_stop_drain_and_restart_preserve_monotonic_generations() {
    let mut lifecycle = ScSourceLifecycle::new();
    assert_eq!(lifecycle.snapshot().phase, SourceLifecyclePhase::Idle);

    assert_eq!(
        lifecycle.apply(SourceLifecycleEvent::StartRequested),
        Some(SourceLifecycleEffect::StartDrivers {
            generation: generation(1),
        })
    );
    assert!(lifecycle.accepts_callback(generation(1)));
    assert!(!lifecycle.accepts_callback(generation(2)));

    assert_eq!(
        lifecycle.apply(SourceLifecycleEvent::StopRequested),
        Some(SourceLifecycleEffect::StopDrivers {
            generation: generation(1),
        })
    );
    assert!(!lifecycle.accepts_callback(generation(1)));
    assert_eq!(
        lifecycle.apply(SourceLifecycleEvent::StopDrained {
            generation: generation(2),
        }),
        None
    );
    assert_eq!(lifecycle.snapshot().phase, SourceLifecyclePhase::Stopping);
    assert_eq!(
        lifecycle.apply(SourceLifecycleEvent::StopDrained {
            generation: generation(1),
        }),
        Some(SourceLifecycleEffect::Stopped {
            generation: Some(generation(1)),
        })
    );

    assert_eq!(
        lifecycle.apply(SourceLifecycleEvent::StartRequested),
        Some(SourceLifecycleEffect::StartDrivers {
            generation: generation(2),
        })
    );
    assert!(!lifecycle.accepts_callback(generation(1)));
    assert!(lifecycle.accepts_callback(generation(2)));
}

#[test]
fn repeated_start_is_typed_and_stop_drivers_is_emitted_once() {
    let mut lifecycle = ScSourceLifecycle::new();
    lifecycle.apply(SourceLifecycleEvent::StartRequested);
    let running = lifecycle.snapshot();
    assert_eq!(
        lifecycle.apply(SourceLifecycleEvent::StartRequested),
        Some(SourceLifecycleEffect::Rejected {
            reason: SourceLifecycleRejection::AlreadyRunning,
            generation: Some(generation(1)),
        })
    );
    assert_eq!(lifecycle.snapshot(), running);

    lifecycle.apply(SourceLifecycleEvent::StopRequested);
    let stopping = lifecycle.snapshot();
    assert_eq!(lifecycle.apply(SourceLifecycleEvent::StopRequested), None);
    assert_eq!(lifecycle.snapshot(), stopping);
    assert_eq!(
        lifecycle.apply(SourceLifecycleEvent::StartRequested),
        Some(SourceLifecycleEffect::Rejected {
            reason: SourceLifecycleRejection::AlreadyRunning,
            generation: Some(generation(1)),
        })
    );
    assert_eq!(lifecycle.snapshot(), stopping);
}

#[test]
fn idle_stop_is_terminal_and_stale_drain_events_are_noops() {
    let mut lifecycle = ScSourceLifecycle::new();
    assert_eq!(
        lifecycle.apply(SourceLifecycleEvent::StopRequested),
        Some(SourceLifecycleEffect::Stopped { generation: None })
    );
    let stopped = lifecycle.snapshot();
    assert_eq!(stopped.phase, SourceLifecyclePhase::Stopped);
    assert_eq!(lifecycle.apply(SourceLifecycleEvent::StopRequested), None);
    assert_eq!(
        lifecycle.apply(SourceLifecycleEvent::StopDrained {
            generation: generation(1),
        }),
        None
    );
    assert_eq!(lifecycle.snapshot(), stopped);
}

#[test]
fn generation_exhaustion_fails_closed_without_reusing_zero() {
    assert_eq!(
        ScSourceLifecycle::with_first_generation(0),
        Err(SourceLifecycleConfigError::InvalidFirstGeneration)
    );
    let mut lifecycle = ScSourceLifecycle::with_first_generation(u64::MAX).unwrap();
    assert_eq!(
        lifecycle.apply(SourceLifecycleEvent::StartRequested),
        Some(SourceLifecycleEffect::StartDrivers {
            generation: generation(u64::MAX),
        })
    );
    lifecycle.apply(SourceLifecycleEvent::StopRequested);
    lifecycle.apply(SourceLifecycleEvent::StopDrained {
        generation: generation(u64::MAX),
    });
    let before = lifecycle.snapshot();
    assert_eq!(
        lifecycle.apply(SourceLifecycleEvent::StartRequested),
        Some(SourceLifecycleEffect::Rejected {
            reason: SourceLifecycleRejection::GenerationExhausted,
            generation: None,
        })
    );
    assert_eq!(lifecycle.snapshot(), before);
}

#[test]
fn randomized_events_preserve_generation_isolation_and_bounds() {
    let mut lifecycle = ScSourceLifecycle::new();
    let mut random = 0x5f37_59df_5a01_9c21_u64;
    for _ in 0..50_000 {
        random = random
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1);
        let event = match random % 3 {
            0 => SourceLifecycleEvent::StartRequested,
            1 => SourceLifecycleEvent::StopRequested,
            _ => SourceLifecycleEvent::StopDrained {
                generation: generation((random >> 1) | 1),
            },
        };
        let effects = usize::from(lifecycle.apply(event).is_some());
        assert!(effects <= MAX_SOURCE_LIFECYCLE_EFFECTS_PER_EVENT);
        let snapshot = lifecycle.snapshot();
        match snapshot.state {
            SourceLifecycleState::Running(current) => {
                assert!(lifecycle.accepts_callback(current));
                assert_eq!(snapshot.active_generation, Some(current));
            }
            SourceLifecycleState::Stopping(current) => {
                assert!(!lifecycle.accepts_callback(current));
                assert_eq!(snapshot.active_generation, Some(current));
            }
            SourceLifecycleState::Idle | SourceLifecycleState::Stopped => {
                assert_eq!(snapshot.active_generation, None);
            }
        }
    }
}
