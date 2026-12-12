#![cfg(feature = "connection-recovery")]

use superconnect_core::connection_recovery::{
    ConnectionEffect, ConnectionEvent, ConnectionFailure, ConnectionRecoveryConfig,
    ConnectionRecoveryConfigError, DialAttemptId, DiscoveryGeneration, DriverRoute, EndpointId,
    PathGeneration, PathState, RecoveryPhase, RecoveryReason, ScConnectionRecovery,
    SessionGeneration, TerminalReason, TimerKind, TimerToken, MAX_BACKOFF_STEPS,
    MAX_EFFECTS_PER_EVENT, MAX_RECOVERY_WINDOW_MS, MAX_RETRY_DELAY_MS,
};

fn config() -> ConnectionRecoveryConfig {
    ConnectionRecoveryConfig::new(&[10, 20, 40], 1_000).unwrap()
}

fn discovery_from(effects: &[ConnectionEffect]) -> DiscoveryGeneration {
    effects
        .iter()
        .find_map(|effect| match effect {
            ConnectionEffect::RefreshDiscovery { generation } => Some(*generation),
            _ => None,
        })
        .expect("test transition must refresh discovery")
}

fn dial_from(effects: &[ConnectionEffect]) -> (DialAttemptId, EndpointId, DriverRoute) {
    effects
        .iter()
        .find_map(|effect| match effect {
            ConnectionEffect::Dial {
                attempt,
                endpoint,
                route,
            } => Some((*attempt, *endpoint, *route)),
            _ => None,
        })
        .expect("test transition must dial")
}

fn timer_from(effects: &[ConnectionEffect], wanted: TimerKind) -> TimerToken {
    effects
        .iter()
        .find_map(|effect| match effect {
            ConnectionEffect::ArmTimer {
                token,
                kind,
                delay_ms: _,
            } if *kind == wanted => Some(*token),
            _ => None,
        })
        .expect("test transition must arm timer")
}

fn session_from(effects: &[ConnectionEffect]) -> SessionGeneration {
    effects
        .iter()
        .find_map(|effect| match effect {
            ConnectionEffect::NotifyConnected { session } => Some(*session),
            _ => None,
        })
        .expect("test transition must connect")
}

fn start_and_make_path_available(
    recovery: &mut ScConnectionRecovery,
    path_generation: u64,
    default_route_ready: bool,
) -> DiscoveryGeneration {
    let start = recovery.apply(ConnectionEvent::Start);
    assert!(start.contains(&ConnectionEffect::NotifyRecovering {
        reason: RecoveryReason::InitialConnect,
    }));
    let path = recovery.apply(ConnectionEvent::PathChanged {
        generation: PathGeneration::new(path_generation),
        state: PathState::Available {
            default_route_ready,
        },
    });
    discovery_from(&path)
}

fn connect(
    recovery: &mut ScConnectionRecovery,
    path_generation: u64,
    endpoint: u64,
) -> (DiscoveryGeneration, DialAttemptId, SessionGeneration) {
    let discovery = start_and_make_path_available(recovery, path_generation, false);
    let dial = recovery.apply(ConnectionEvent::EndpointObserved {
        generation: discovery,
        endpoint: EndpointId::new(endpoint),
    });
    let (attempt, actual_endpoint, route) = dial_from(&dial);
    assert_eq!(actual_endpoint, EndpointId::new(endpoint));
    assert_eq!(route, DriverRoute::PreferredInterface);
    assert!(recovery
        .apply(ConnectionEvent::DialStarted { attempt })
        .is_empty());
    let connected = recovery.apply(ConnectionEvent::DialSucceeded { attempt });
    (discovery, attempt, session_from(&connected))
}

#[test]
fn start_and_unavailable_path_wait_without_becoming_terminal() {
    let mut recovery = ScConnectionRecovery::new(config());
    let start = recovery.apply(ConnectionEvent::Start);
    assert!(start.contains(&ConnectionEffect::WaitForPath {
        after_generation: PathGeneration::INVALID,
    }));
    assert!(start.contains(&ConnectionEffect::NotifyRecovering {
        reason: RecoveryReason::InitialConnect,
    }));
    assert_eq!(
        start.iter().find_map(|effect| match effect {
            ConnectionEffect::ArmTimer {
                kind: TimerKind::RecoveryWindow,
                delay_ms,
                ..
            } => Some(*delay_ms),
            _ => None,
        }),
        Some(1_000)
    );
    let first_discovery = discovery_from(&start);

    let unavailable = recovery.apply(ConnectionEvent::PathChanged {
        generation: PathGeneration::new(1),
        state: PathState::Unavailable,
    });
    let second_discovery = discovery_from(&unavailable);
    assert!(second_discovery > first_discovery);
    assert!(unavailable.contains(&ConnectionEffect::WaitForPath {
        after_generation: PathGeneration::new(1),
    }));
    assert!(unavailable.contains(&ConnectionEffect::NotifyRecovering {
        reason: RecoveryReason::PathUnavailable,
    }));
    assert!(!unavailable
        .iter()
        .any(|effect| matches!(effect, ConnectionEffect::NotifyTerminal { .. })));
    assert_eq!(recovery.snapshot().phase, RecoveryPhase::Recovering);
}

#[test]
fn latest_discovery_endpoint_preempts_old_attempt_and_stale_callbacks_are_noops() {
    let mut recovery = ScConnectionRecovery::new(config());
    let initial_discovery = discovery_from(&recovery.apply(ConnectionEvent::Start));
    let path_effects = recovery.apply(ConnectionEvent::PathChanged {
        generation: PathGeneration::new(1),
        state: PathState::Available {
            default_route_ready: false,
        },
    });
    let current_discovery = discovery_from(&path_effects);
    assert!(recovery
        .apply(ConnectionEvent::EndpointObserved {
            generation: initial_discovery,
            endpoint: EndpointId::new(100),
        })
        .is_empty());
    assert!(recovery
        .apply(ConnectionEvent::EndpointObserved {
            generation: current_discovery,
            endpoint: EndpointId::INVALID,
        })
        .is_empty());
    assert_eq!(recovery.snapshot().attempt, None);
    assert_eq!(recovery.snapshot().endpoint, None);

    let first_dial = recovery.apply(ConnectionEvent::EndpointObserved {
        generation: current_discovery,
        endpoint: EndpointId::new(101),
    });
    let (first_attempt, _, _) = dial_from(&first_dial);
    recovery.apply(ConnectionEvent::DialStarted {
        attempt: first_attempt,
    });
    assert!(recovery
        .apply(ConnectionEvent::EndpointObserved {
            generation: current_discovery,
            endpoint: EndpointId::new(101),
        })
        .is_empty());

    let replacement = recovery.apply(ConnectionEvent::EndpointObserved {
        generation: current_discovery,
        endpoint: EndpointId::new(202),
    });
    let (second_attempt, endpoint, _) = dial_from(&replacement);
    assert!(second_attempt > first_attempt);
    assert_eq!(endpoint, EndpointId::new(202));
    assert!(replacement.contains(&ConnectionEffect::CancelAttempt {
        attempt: first_attempt,
    }));

    assert!(recovery
        .apply(ConnectionEvent::DialStarted {
            attempt: first_attempt,
        })
        .is_empty());
    assert!(recovery
        .apply(ConnectionEvent::DialFailed {
            attempt: first_attempt,
            failure: ConnectionFailure::Timeout,
        })
        .is_empty());
    assert!(recovery
        .apply(ConnectionEvent::DialSucceeded {
            attempt: first_attempt,
        })
        .is_empty());
    assert_eq!(recovery.snapshot().attempt, Some(second_attempt));

    let path_replaced = recovery.apply(ConnectionEvent::PathChanged {
        generation: PathGeneration::new(2),
        state: PathState::Available {
            default_route_ready: false,
        },
    });
    assert!(path_replaced.contains(&ConnectionEffect::CancelAttempt {
        attempt: second_attempt,
    }));
    let replacement_discovery = discovery_from(&path_replaced);
    assert!(!path_replaced
        .iter()
        .any(|effect| matches!(effect, ConnectionEffect::Dial { .. })));
    assert!(recovery
        .apply(ConnectionEvent::DialSucceeded {
            attempt: second_attempt,
        })
        .is_empty());
    let fresh_same_address = recovery.apply(ConnectionEvent::EndpointObserved {
        generation: replacement_discovery,
        endpoint: EndpointId::new(202),
    });
    let (third_attempt, endpoint, _) = dial_from(&fresh_same_address);
    assert!(third_attempt > second_attempt);
    assert_eq!(endpoint, EndpointId::new(202));
}

#[test]
fn path_restore_cancels_retry_and_requires_a_fresh_endpoint_snapshot() {
    let mut recovery = ScConnectionRecovery::new(config());
    let discovery = start_and_make_path_available(&mut recovery, 1, false);
    let first_dial = recovery.apply(ConnectionEvent::EndpointObserved {
        generation: discovery,
        endpoint: EndpointId::new(1),
    });
    let (attempt, _, _) = dial_from(&first_dial);
    let failed = recovery.apply(ConnectionEvent::DialFailed {
        attempt,
        failure: ConnectionFailure::NetworkUnreachable,
    });
    let retry = timer_from(&failed, TimerKind::Retry);
    let failed_discovery = discovery_from(&failed);

    let restored = recovery.apply(ConnectionEvent::PathChanged {
        generation: PathGeneration::new(2),
        state: PathState::Available {
            default_route_ready: false,
        },
    });
    let restored_discovery = discovery_from(&restored);
    assert!(restored_discovery > failed_discovery);
    assert!(restored.contains(&ConnectionEffect::CancelTimer { token: retry }));
    assert!(!restored
        .iter()
        .any(|effect| matches!(effect, ConnectionEffect::Dial { .. })));
    assert!(recovery
        .apply(ConnectionEvent::EndpointObserved {
            generation: failed_discovery,
            endpoint: EndpointId::new(1),
        })
        .is_empty());
    assert!(recovery
        .apply(ConnectionEvent::PathChanged {
            generation: PathGeneration::new(1),
            state: PathState::Unavailable,
        })
        .is_empty());

    let fresh = recovery.apply(ConnectionEvent::EndpointObserved {
        generation: restored_discovery,
        endpoint: EndpointId::new(2),
    });
    let (_, endpoint, _) = dial_from(&fresh);
    assert_eq!(endpoint, EndpointId::new(2));
}

#[test]
fn vpn_failure_uses_default_route_only_as_a_driver_effect() {
    let mut recovery = ScConnectionRecovery::new(config());
    let discovery = start_and_make_path_available(&mut recovery, 1, true);
    let preferred = recovery.apply(ConnectionEvent::EndpointObserved {
        generation: discovery,
        endpoint: EndpointId::new(55),
    });
    let (preferred_attempt, _, preferred_route) = dial_from(&preferred);
    assert_eq!(preferred_route, DriverRoute::PreferredInterface);

    let fallback = recovery.apply(ConnectionEvent::DialFailed {
        attempt: preferred_attempt,
        failure: ConnectionFailure::NetworkDown,
    });
    let (fallback_attempt, endpoint, route) = dial_from(&fallback);
    assert!(fallback_attempt > preferred_attempt);
    assert_eq!(endpoint, EndpointId::new(55));
    assert_eq!(route, DriverRoute::DefaultRoute);
    assert!(!fallback
        .iter()
        .any(|effect| matches!(effect, ConnectionEffect::NotifyTerminal { .. })));
}

#[test]
fn recoverable_failures_refresh_or_retry_but_never_become_terminal() {
    let failures = [
        ConnectionFailure::NetworkDown,
        ConnectionFailure::NetworkUnreachable,
        ConnectionFailure::PathLost,
        ConnectionFailure::AddressChanged,
        ConnectionFailure::Timeout,
    ];
    for (index, failure) in failures.into_iter().enumerate() {
        let mut recovery = ScConnectionRecovery::new(config());
        let discovery = start_and_make_path_available(&mut recovery, 1, false);
        let dial = recovery.apply(ConnectionEvent::EndpointObserved {
            generation: discovery,
            endpoint: EndpointId::new(100 + index as u64),
        });
        let (attempt, _, _) = dial_from(&dial);
        let effects = recovery.apply(ConnectionEvent::DialFailed { attempt, failure });
        assert!(effects.iter().any(|effect| matches!(
            effect,
            ConnectionEffect::RefreshDiscovery { .. }
                | ConnectionEffect::WaitForPath { .. }
                | ConnectionEffect::ArmTimer {
                    kind: TimerKind::Retry,
                    ..
                }
        )));
        assert!(!effects
            .iter()
            .any(|effect| matches!(effect, ConnectionEffect::NotifyTerminal { .. })));
        assert_eq!(recovery.snapshot().phase, RecoveryPhase::Recovering);
    }
}

#[test]
fn terminal_failures_recovery_window_and_user_cancel_make_late_callbacks_noops() {
    for (failure, reason) in [
        (
            ConnectionFailure::AuthenticationRejected,
            TerminalReason::AuthenticationRejected,
        ),
        (
            ConnectionFailure::ProtocolIncompatible,
            TerminalReason::ProtocolIncompatible,
        ),
        (
            ConnectionFailure::UserCancelled,
            TerminalReason::UserCancelled,
        ),
    ] {
        let mut recovery = ScConnectionRecovery::new(config());
        let discovery = start_and_make_path_available(&mut recovery, 1, false);
        let dial = recovery.apply(ConnectionEvent::EndpointObserved {
            generation: discovery,
            endpoint: EndpointId::new(9),
        });
        let (attempt, _, _) = dial_from(&dial);
        let terminal = recovery.apply(ConnectionEvent::DialFailed { attempt, failure });
        assert!(terminal.contains(&ConnectionEffect::NotifyTerminal { reason }));
        assert_eq!(recovery.snapshot().phase, RecoveryPhase::Terminal);
        assert!(recovery
            .apply(ConnectionEvent::DialSucceeded { attempt })
            .is_empty());
    }

    let mut expired = ScConnectionRecovery::new(config());
    let start = expired.apply(ConnectionEvent::Start);
    let window = timer_from(&start, TimerKind::RecoveryWindow);
    let terminal = expired.apply(ConnectionEvent::TimerFired { token: window });
    assert!(terminal.contains(&ConnectionEffect::NotifyTerminal {
        reason: TerminalReason::RecoveryWindowExpired,
    }));
    assert_eq!(expired.snapshot().phase, RecoveryPhase::Terminal);

    let mut cancelled = ScConnectionRecovery::new(config());
    let start = cancelled.apply(ConnectionEvent::Start);
    let discovery = discovery_from(&start);
    let window = timer_from(&start, TimerKind::RecoveryWindow);
    let cancel = cancelled.apply(ConnectionEvent::UserDisconnected);
    assert!(cancel.contains(&ConnectionEffect::CancelTimer { token: window }));
    assert!(cancel.contains(&ConnectionEffect::NotifyTerminal {
        reason: TerminalReason::UserCancelled,
    }));
    assert_eq!(cancelled.snapshot().phase, RecoveryPhase::Cancelled);
    assert!(cancelled
        .apply(ConnectionEvent::EndpointObserved {
            generation: discovery,
            endpoint: EndpointId::new(8),
        })
        .is_empty());
    assert!(cancelled
        .apply(ConnectionEvent::TimerFired {
            token: TimerToken::new(123),
        })
        .is_empty());
}

#[test]
fn discovery_loss_keeps_a_healthy_session_and_heartbeat_expiry_recovers() {
    let mut recovery = ScConnectionRecovery::new(config());
    let (discovery, _, session) = connect(&mut recovery, 1, 33);
    assert!(recovery
        .apply(ConnectionEvent::DiscoveryUnavailable {
            generation: discovery,
        })
        .is_empty());
    assert_eq!(recovery.snapshot().phase, RecoveryPhase::Connected);
    assert_eq!(recovery.snapshot().session, Some(session));

    assert!(recovery
        .apply(ConnectionEvent::HeartbeatExpired {
            session: SessionGeneration::new(session.get() + 1),
        })
        .is_empty());
    let recovering = recovery.apply(ConnectionEvent::HeartbeatExpired { session });
    assert!(recovering.contains(&ConnectionEffect::CloseSession { session }));
    assert!(recovering.contains(&ConnectionEffect::NotifyRecovering {
        reason: RecoveryReason::HeartbeatExpired,
    }));
    assert!(recovering
        .iter()
        .any(|effect| matches!(effect, ConnectionEffect::RefreshDiscovery { .. })));
    assert!(!recovering
        .iter()
        .any(|effect| matches!(effect, ConnectionEffect::WaitForPath { .. })));
    assert_eq!(recovery.snapshot().phase, RecoveryPhase::Recovering);
    assert_eq!(recovery.snapshot().session, None);
}

#[test]
fn retry_timer_wakes_discovery_and_fresh_endpoint_cancels_the_next_sleep() {
    let mut recovery = ScConnectionRecovery::new(config());
    let discovery = start_and_make_path_available(&mut recovery, 1, false);
    let dial = recovery.apply(ConnectionEvent::EndpointObserved {
        generation: discovery,
        endpoint: EndpointId::new(7),
    });
    let (attempt, _, _) = dial_from(&dial);
    let failed = recovery.apply(ConnectionEvent::DialFailed {
        attempt,
        failure: ConnectionFailure::Timeout,
    });
    let first_retry = timer_from(&failed, TimerKind::Retry);
    assert!(recovery
        .apply(ConnectionEvent::TimerFired {
            token: TimerToken::new(first_retry.get() + 999),
        })
        .is_empty());

    let wake = recovery.apply(ConnectionEvent::TimerFired { token: first_retry });
    let wake_discovery = discovery_from(&wake);
    let second_retry = timer_from(&wake, TimerKind::Retry);
    assert!(second_retry > first_retry);
    let fresh = recovery.apply(ConnectionEvent::EndpointObserved {
        generation: wake_discovery,
        endpoint: EndpointId::new(8),
    });
    assert!(fresh.contains(&ConnectionEffect::CancelTimer {
        token: second_retry,
    }));
    let (_, endpoint, _) = dial_from(&fresh);
    assert_eq!(endpoint, EndpointId::new(8));
}

#[test]
fn repeated_rediscovery_advances_only_elapsed_retry_delays() {
    let mut recovery = ScConnectionRecovery::new(config());
    let mut discovery = start_and_make_path_available(&mut recovery, 1, false);
    let window = recovery.snapshot().recovery_timer;
    let mut previous = None;
    for (index, delay) in [10, 20, 40, 40, 40].into_iter().enumerate() {
        let fresh = recovery.apply(ConnectionEvent::EndpointObserved {
            generation: discovery,
            endpoint: EndpointId::new(index as u64 + 1),
        });
        if let Some(token) = previous {
            assert!(fresh.contains(&ConnectionEffect::CancelTimer { token }));
            assert!(recovery
                .apply(ConnectionEvent::TimerFired { token })
                .is_empty());
        }
        let (attempt, _, _) = dial_from(&fresh);
        let failed = recovery.apply(ConnectionEvent::DialFailed {
            attempt,
            failure: ConnectionFailure::Timeout,
        });
        let token = timer_from(&failed, TimerKind::Retry);
        assert!(
            failed.contains(&ConnectionEffect::ArmTimer {
                token,
                kind: TimerKind::Retry,
                delay_ms: delay,
            }),
            "unexpected retry for rediscovery {index}: {failed:?}"
        );
        assert_eq!(recovery.snapshot().recovery_timer, window);
        let wake = recovery.apply(ConnectionEvent::TimerFired { token });
        previous = Some(timer_from(&wake, TimerKind::Retry));
        discovery = discovery_from(&wake);
    }
    let changed = recovery.apply(ConnectionEvent::PathChanged {
        generation: PathGeneration::new(2),
        state: PathState::Available {
            default_route_ready: false,
        },
    });
    assert_eq!(recovery.snapshot().backoff_step, 0);
    let dial = recovery.apply(ConnectionEvent::EndpointObserved {
        generation: discovery_from(&changed),
        endpoint: EndpointId::new(20),
    });
    let (attempt, _, _) = dial_from(&dial);
    recovery.apply(ConnectionEvent::DialSucceeded { attempt });
    assert_eq!(recovery.snapshot().backoff_step, 0);
    assert!(recovery.snapshot().recovery_timer.is_none());
}

#[test]
fn twenty_network_switches_reconnect_only_with_each_fresh_endpoint() {
    let mut recovery = ScConnectionRecovery::new(config());
    let (_, mut previous_attempt, mut session) = connect(&mut recovery, 1, 1_000);
    let mut path_generation = 1_u64;

    for cycle in 0..20_u64 {
        path_generation += 1;
        let unavailable = recovery.apply(ConnectionEvent::PathChanged {
            generation: PathGeneration::new(path_generation),
            state: PathState::Unavailable,
        });
        let stale_discovery = discovery_from(&unavailable);
        assert!(unavailable.contains(&ConnectionEffect::CloseSession { session }));

        path_generation += 1;
        let restored = recovery.apply(ConnectionEvent::PathChanged {
            generation: PathGeneration::new(path_generation),
            state: PathState::Available {
                default_route_ready: cycle % 2 == 0,
            },
        });
        let fresh_discovery = discovery_from(&restored);
        assert!(fresh_discovery > stale_discovery);
        assert!(recovery
            .apply(ConnectionEvent::EndpointObserved {
                generation: stale_discovery,
                endpoint: EndpointId::new(2_000 + cycle),
            })
            .is_empty());

        let dial = recovery.apply(ConnectionEvent::EndpointObserved {
            generation: fresh_discovery,
            endpoint: EndpointId::new(3_000 + cycle),
        });
        let (attempt, endpoint, _) = dial_from(&dial);
        assert!(attempt > previous_attempt);
        assert_eq!(endpoint, EndpointId::new(3_000 + cycle));
        assert!(recovery
            .apply(ConnectionEvent::DialSucceeded {
                attempt: previous_attempt,
            })
            .is_empty());
        session = session_from(&recovery.apply(ConnectionEvent::DialSucceeded { attempt }));
        previous_attempt = attempt;
        assert_eq!(recovery.snapshot().phase, RecoveryPhase::Connected);
    }
}

#[test]
fn configuration_and_request_space_are_bounded_without_panics() {
    assert_eq!(
        ConnectionRecoveryConfig::new(&[], 1_000),
        Err(ConnectionRecoveryConfigError::EmptyBackoff)
    );
    assert_eq!(
        ConnectionRecoveryConfig::new(&[1; MAX_BACKOFF_STEPS + 1], 1_000),
        Err(ConnectionRecoveryConfigError::TooManyBackoffSteps {
            requested: MAX_BACKOFF_STEPS + 1,
            maximum: MAX_BACKOFF_STEPS,
        })
    );
    assert_eq!(
        ConnectionRecoveryConfig::new(&[0], 1_000),
        Err(ConnectionRecoveryConfigError::InvalidRetryDelay { index: 0 })
    );
    assert_eq!(
        ConnectionRecoveryConfig::new(&[MAX_RETRY_DELAY_MS + 1], 1_000),
        Err(ConnectionRecoveryConfigError::InvalidRetryDelay { index: 0 })
    );
    assert_eq!(
        ConnectionRecoveryConfig::new(&[20, 10], 1_000),
        Err(ConnectionRecoveryConfigError::BackoffNotMonotonic { index: 1 })
    );
    assert_eq!(
        ConnectionRecoveryConfig::new(&[10], MAX_RECOVERY_WINDOW_MS + 1),
        Err(ConnectionRecoveryConfigError::InvalidRecoveryWindow)
    );
    assert_eq!(
        ScConnectionRecovery::with_request_seed(config(), 0),
        Err(ConnectionRecoveryConfigError::InvalidRequestSeed)
    );

    let mut exhausted = ScConnectionRecovery::with_request_seed(config(), u64::MAX).unwrap();
    let effects = exhausted.apply(ConnectionEvent::Start);
    assert!(effects.contains(&ConnectionEffect::NotifyTerminal {
        reason: TerminalReason::IdentifierSpaceExhausted,
    }));
    assert_eq!(exhausted.snapshot().phase, RecoveryPhase::Terminal);
    assert!(exhausted.apply(ConnectionEvent::Start).is_empty());
}

#[test]
fn randomized_events_keep_resources_and_effects_bounded() {
    let mut recovery = ScConnectionRecovery::new(config());
    let mut random = 0xd1b5_4a32_d192_ed03_u64;
    let mut last_attempt = DialAttemptId::INVALID;
    let mut last_discovery = DiscoveryGeneration::INVALID;
    let mut last_session = SessionGeneration::INVALID;
    let mut last_timer = TimerToken::INVALID;
    let mut path_generation = 0_u64;

    for _ in 0..50_000 {
        if matches!(
            recovery.snapshot().phase,
            RecoveryPhase::Terminal | RecoveryPhase::Cancelled
        ) {
            recovery = ScConnectionRecovery::new(config());
            last_attempt = DialAttemptId::INVALID;
            last_discovery = DiscoveryGeneration::INVALID;
            last_session = SessionGeneration::INVALID;
            last_timer = TimerToken::INVALID;
        }
        random = random
            .wrapping_mul(2_862_933_555_777_941_757)
            .wrapping_add(3_037_000_493);
        let event = match random % 11 {
            0 => ConnectionEvent::Start,
            1 => {
                path_generation = path_generation.saturating_add(1);
                ConnectionEvent::PathChanged {
                    generation: PathGeneration::new(path_generation),
                    state: if random & 0x100 == 0 {
                        PathState::Unavailable
                    } else {
                        PathState::Available {
                            default_route_ready: random & 0x200 != 0,
                        }
                    },
                }
            }
            2 => ConnectionEvent::EndpointObserved {
                generation: if random & 0x400 == 0 {
                    last_discovery
                } else {
                    DiscoveryGeneration::new(random.rotate_left(9) | 1)
                },
                endpoint: EndpointId::new(random.rotate_left(17)),
            },
            3 => ConnectionEvent::DiscoveryUnavailable {
                generation: last_discovery,
            },
            4 => ConnectionEvent::DialStarted {
                attempt: last_attempt,
            },
            5 => ConnectionEvent::DialFailed {
                attempt: last_attempt,
                failure: match (random >> 20) % 5 {
                    0 => ConnectionFailure::NetworkDown,
                    1 => ConnectionFailure::NetworkUnreachable,
                    2 => ConnectionFailure::PathLost,
                    3 => ConnectionFailure::AddressChanged,
                    _ => ConnectionFailure::Timeout,
                },
            },
            6 => ConnectionEvent::DialSucceeded {
                attempt: last_attempt,
            },
            7 => ConnectionEvent::TimerFired { token: last_timer },
            8 => ConnectionEvent::HeartbeatExpired {
                session: last_session,
            },
            9 => ConnectionEvent::ConnectionLost {
                session: last_session,
                failure: ConnectionFailure::NetworkDown,
            },
            _ => ConnectionEvent::UserDisconnected,
        };
        let effects = recovery.apply(event);
        assert!(effects.len() <= MAX_EFFECTS_PER_EVENT);
        for effect in effects {
            match effect {
                ConnectionEffect::RefreshDiscovery { generation } => {
                    assert_ne!(generation, DiscoveryGeneration::INVALID);
                    last_discovery = generation;
                }
                ConnectionEffect::Dial { attempt, .. } => {
                    assert_ne!(attempt, DialAttemptId::INVALID);
                    last_attempt = attempt;
                }
                ConnectionEffect::ArmTimer { token, .. } => {
                    assert_ne!(token, TimerToken::INVALID);
                    last_timer = token;
                }
                ConnectionEffect::NotifyConnected { session } => {
                    assert_ne!(session, SessionGeneration::INVALID);
                    last_session = session;
                }
                _ => {}
            }
        }

        let snapshot = recovery.snapshot();
        assert!(!(snapshot.attempt.is_some() && snapshot.session.is_some()));
        assert!(snapshot.backoff_step <= MAX_BACKOFF_STEPS);
        if snapshot.phase == RecoveryPhase::Connected {
            assert!(snapshot.session.is_some());
            assert!(snapshot.attempt.is_none());
            assert!(snapshot.retry_timer.is_none());
            assert!(snapshot.recovery_timer.is_none());
        }
        if matches!(
            snapshot.phase,
            RecoveryPhase::Terminal | RecoveryPhase::Cancelled
        ) {
            assert!(snapshot.attempt.is_none());
            assert!(snapshot.session.is_none());
            assert!(snapshot.retry_timer.is_none());
            assert!(snapshot.recovery_timer.is_none());
        }
    }
}
