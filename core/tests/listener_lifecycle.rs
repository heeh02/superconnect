use std::collections::BTreeMap;

use serde_json::Value;
use superconnect_core::listener_lifecycle::*;

fn config(wired: bool) -> ListenerLifecycleConfig {
    ListenerLifecycleConfig::new(wired, &[10, 20, 40]).unwrap()
}

fn route_name(route: ListenerRoute) -> &'static str {
    match route {
        ListenerRoute::Wired => "wired",
        ListenerRoute::Wireless => "wireless",
    }
}

fn status_name(status: ListenerStatus) -> &'static str {
    match status {
        ListenerStatus::AppStarted => "appStarted",
        ListenerStatus::AppStopped => "appStopped",
        ListenerStatus::Binding => "binding",
        ListenerStatus::Listening => "listening",
        ListenerStatus::RetryScheduled => "retryScheduled",
        ListenerStatus::EndpointUnavailable => "endpointUnavailable",
        ListenerStatus::RouteStopped => "routeStopped",
        ListenerStatus::IdentifierSpaceExhausted => "identifierSpaceExhausted",
    }
}

fn effect_string(effect: ListenerEffect) -> String {
    match effect {
        ListenerEffect::StartListener {
            route,
            endpoint_generation,
            attempt,
        } => format!(
            "start:{}:{}:{}",
            route_name(route),
            endpoint_generation.map_or(0, |value| value.get()),
            attempt.get()
        ),
        ListenerEffect::StopListener { route, attempt } => {
            format!("stop:{}:{}", route_name(route), attempt.get())
        }
        ListenerEffect::ArmTimer {
            route,
            token,
            delay_ms,
        } => format!("arm:{}:{}:{}", route_name(route), token.get(), delay_ms),
        ListenerEffect::CancelTimer { route, token } => {
            format!("cancel:{}:{}", route_name(route), token.get())
        }
        ListenerEffect::Status {
            route,
            status,
            endpoint_generation,
            attempt,
            retry_token,
            delay_ms,
            backoff_step,
        } => format!(
            "status:{}:{}:{}:{}:{}:{}:{}",
            route.map_or("none", route_name),
            status_name(status),
            endpoint_generation.map_or(0, |value| value.get()),
            attempt.map_or(0, |value| value.get()),
            retry_token.map_or(0, |value| value.get()),
            delay_ms,
            backoff_step
        ),
    }
}

fn route(value: &Value) -> ListenerRoute {
    match value.as_str().unwrap() {
        "wired" => ListenerRoute::Wired,
        "wireless" => ListenerRoute::Wireless,
        other => panic!("unknown route {other}"),
    }
}

fn event(value: &Value) -> ListenerEvent {
    let id = |name: &str| value[name].as_u64().unwrap();
    match value["type"].as_str().unwrap() {
        "appStarted" => ListenerEvent::AppStarted,
        "appStopped" => ListenerEvent::AppStopped,
        "wirelessEndpointAvailable" => ListenerEvent::WirelessEndpointAvailable {
            generation: ListenerEndpointGeneration::new(id("generation")),
        },
        "wirelessEndpointChanged" => ListenerEvent::WirelessEndpointChanged {
            generation: ListenerEndpointGeneration::new(id("generation")),
        },
        "wirelessEndpointUnavailable" => ListenerEvent::WirelessEndpointUnavailable {
            generation: ListenerEndpointGeneration::new(id("generation")),
        },
        "bindSucceeded" => ListenerEvent::BindSucceeded {
            route: route(&value["route"]),
            attempt: ListenerBindAttemptId::new(id("attempt")),
        },
        "bindFailed" => ListenerEvent::BindFailed {
            route: route(&value["route"]),
            attempt: ListenerBindAttemptId::new(id("attempt")),
        },
        "timerFired" => ListenerEvent::TimerFired {
            route: route(&value["route"]),
            token: ListenerTimerToken::new(id("token")),
        },
        other => panic!("unknown event {other}"),
    }
}

#[test]
fn shared_legacy_listener_vectors_remain_compatible() {
    let document: Value = serde_json::from_str(include_str!(
        "../../shared/lifecycle/session-admission-vectors.json"
    ))
    .unwrap();
    for vector in document["listenerCases"].as_array().unwrap() {
        let mut lifecycle = ScListenerLifecycle::new(config(true));
        let mut generation = 0_u64;
        let mut endpoints = BTreeMap::<u64, String>::new();
        let mut actions = Vec::new();
        for item in vector["events"].as_array().unwrap() {
            let core_event = match item["type"].as_str().unwrap() {
                "appStarted" => ListenerEvent::AppStarted,
                "appStopped" => ListenerEvent::AppStopped,
                "wirelessEnabled" => {
                    generation += 1;
                    endpoints.insert(generation, item["address"].as_str().unwrap().to_owned());
                    ListenerEvent::WirelessEndpointAvailable {
                        generation: ListenerEndpointGeneration::new(generation),
                    }
                }
                "wifiAddressChanged" => {
                    generation += 1;
                    endpoints.insert(generation, item["address"].as_str().unwrap().to_owned());
                    ListenerEvent::WirelessEndpointChanged {
                        generation: ListenerEndpointGeneration::new(generation),
                    }
                }
                "wirelessDisabled" => {
                    generation += 1;
                    ListenerEvent::WirelessEndpointUnavailable {
                        generation: ListenerEndpointGeneration::new(generation),
                    }
                }
                other => panic!("unknown legacy event {other}"),
            };
            for effect in lifecycle.apply(core_event) {
                match effect {
                    ListenerEffect::StartListener {
                        route: ListenerRoute::Wired,
                        ..
                    } => actions.push("startWired:127.0.0.1:8888".to_owned()),
                    ListenerEffect::StartListener {
                        route: ListenerRoute::Wireless,
                        endpoint_generation: Some(endpoint),
                        ..
                    } => actions.push(format!(
                        "startLan:{}:8888",
                        endpoints.get(&endpoint.get()).unwrap()
                    )),
                    ListenerEffect::StopListener {
                        route: ListenerRoute::Wired,
                        ..
                    } => actions.push("stopWired".to_owned()),
                    ListenerEffect::StopListener {
                        route: ListenerRoute::Wireless,
                        ..
                    } => actions.push("stopLan".to_owned()),
                    _ => {}
                }
            }
        }
        let expected: Vec<_> = vector["expectedActions"]
            .as_array()
            .unwrap()
            .iter()
            .map(|item| item.as_str().unwrap().to_owned())
            .collect();
        assert_eq!(actions, expected, "{}", vector["name"]);
        let snapshot = lifecycle.snapshot();
        assert_eq!(
            snapshot.running,
            vector["expectedRunning"].as_bool().unwrap()
        );
        let current_lan = if snapshot.running && snapshot.wireless.attempt.is_some() {
            snapshot
                .wireless_endpoint_generation
                .and_then(|value| endpoints.get(&value.get()).cloned())
        } else {
            None
        };
        assert_eq!(
            current_lan.as_deref(),
            vector["expectedLanAddress"].as_str(),
            "{}",
            vector["name"]
        );
    }
}

#[test]
fn shared_core_listener_vectors_cover_generation_and_cancellation() {
    let document: Value = serde_json::from_str(include_str!(
        "../../shared/lifecycle/session-admission-vectors.json"
    ))
    .unwrap();
    for vector in document["listenerCoreCases"].as_array().unwrap() {
        let delays: Vec<_> = vector["retryDelaysMs"]
            .as_array()
            .unwrap()
            .iter()
            .map(|item| item.as_u64().unwrap())
            .collect();
        let config =
            ListenerLifecycleConfig::new(vector["wiredEnabled"].as_bool().unwrap(), &delays)
                .unwrap();
        let mut lifecycle = ScListenerLifecycle::with_operation_seed(
            config,
            vector["firstOperationId"].as_u64().unwrap(),
        )
        .unwrap();
        let actual: Vec<_> = vector["events"]
            .as_array()
            .unwrap()
            .iter()
            .flat_map(|item| lifecycle.apply(event(item)))
            .map(effect_string)
            .collect();
        let expected: Vec<_> = vector["expectedEffects"]
            .as_array()
            .unwrap()
            .iter()
            .map(|item| item.as_str().unwrap().to_owned())
            .collect();
        assert_eq!(actual, expected, "{}", vector["name"]);
    }
}

fn assert_route_invariants(snapshot: ListenerRouteSnapshot) {
    match snapshot.phase {
        ListenerPhase::Stopped => {
            assert!(snapshot.attempt.is_none());
            assert!(snapshot.retry_timer.is_none());
        }
        ListenerPhase::Binding | ListenerPhase::Listening => {
            assert!(snapshot.attempt.is_some());
            assert!(snapshot.retry_timer.is_none());
        }
        ListenerPhase::WaitingRetry => {
            assert!(snapshot.attempt.is_none());
            assert!(snapshot.retry_timer.is_some());
        }
    }
    assert!(snapshot.backoff_step <= 3);
}

fn assert_invariants(lifecycle: &ScListenerLifecycle) {
    let state = lifecycle.snapshot();
    assert_route_invariants(state.wired);
    assert_route_invariants(state.wireless);
    assert_eq!(state.wired.endpoint_generation, None);
    assert_eq!(
        state.wireless.endpoint_generation,
        state.wireless_endpoint_generation
    );
    if !state.running {
        assert_eq!(state.wired.phase, ListenerPhase::Stopped);
        assert_eq!(state.wireless.phase, ListenerPhase::Stopped);
    }
}

#[test]
fn twenty_network_change_cycles_converge_without_stale_ownership() {
    let mut lifecycle = ScListenerLifecycle::new(config(true));
    let mut generation = 1_u64;
    for _ in 0..20 {
        lifecycle.apply(ListenerEvent::AppStarted);
        let wired = lifecycle.snapshot().wired.attempt.unwrap();
        lifecycle.apply(ListenerEvent::BindSucceeded {
            route: ListenerRoute::Wired,
            attempt: wired,
        });
        lifecycle.apply(ListenerEvent::WirelessEndpointAvailable {
            generation: ListenerEndpointGeneration::new(generation),
        });
        let first = lifecycle.snapshot().wireless.attempt.unwrap();
        lifecycle.apply(ListenerEvent::BindFailed {
            route: ListenerRoute::Wireless,
            attempt: first,
        });
        let timer = lifecycle.snapshot().wireless.retry_timer.unwrap();
        lifecycle.apply(ListenerEvent::TimerFired {
            route: ListenerRoute::Wireless,
            token: timer,
        });
        let second = lifecycle.snapshot().wireless.attempt.unwrap();
        assert_ne!(first, second);
        lifecycle.apply(ListenerEvent::BindSucceeded {
            route: ListenerRoute::Wireless,
            attempt: second,
        });
        generation += 1;
        lifecycle.apply(ListenerEvent::WirelessEndpointUnavailable {
            generation: ListenerEndpointGeneration::new(generation),
        });
        lifecycle.apply(ListenerEvent::BindSucceeded {
            route: ListenerRoute::Wireless,
            attempt: second,
        });
        lifecycle.apply(ListenerEvent::AppStopped);
        assert_invariants(&lifecycle);
        generation += 1;
    }
}

#[test]
fn randomized_traces_preserve_single_owner_invariants() {
    let mut lifecycle = ScListenerLifecycle::new(config(true));
    let mut random = 0x4d59_5df4_d0f3_3173_u64;
    for _ in 0..20_000 {
        random = random
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1);
        let id = (random >> 8) | 1;
        let route = if random & 1 == 0 {
            ListenerRoute::Wired
        } else {
            ListenerRoute::Wireless
        };
        let event = match random % 8 {
            0 => ListenerEvent::AppStarted,
            1 => ListenerEvent::AppStopped,
            2 => ListenerEvent::WirelessEndpointAvailable {
                generation: ListenerEndpointGeneration::new(id),
            },
            3 => ListenerEvent::WirelessEndpointChanged {
                generation: ListenerEndpointGeneration::new(id),
            },
            4 => ListenerEvent::WirelessEndpointUnavailable {
                generation: ListenerEndpointGeneration::new(id),
            },
            5 => ListenerEvent::BindSucceeded {
                route,
                attempt: ListenerBindAttemptId::new(id),
            },
            6 => ListenerEvent::BindFailed {
                route,
                attempt: ListenerBindAttemptId::new(id),
            },
            _ => ListenerEvent::TimerFired {
                route,
                token: ListenerTimerToken::new(id),
            },
        };
        assert!(lifecycle.apply(event).len() <= MAX_LISTENER_EFFECTS_PER_EVENT);
        assert_invariants(&lifecycle);
    }
}

#[test]
fn optional_wired_route_and_capped_backoff_fail_closed() {
    let mut lifecycle = ScListenerLifecycle::new(config(false));
    let started = lifecycle.apply(ListenerEvent::AppStarted);
    assert!(!started.iter().any(|effect| matches!(
        effect,
        ListenerEffect::StartListener {
            route: ListenerRoute::Wired,
            ..
        }
    )));

    lifecycle.apply(ListenerEvent::WirelessEndpointAvailable {
        generation: ListenerEndpointGeneration::new(1),
    });
    for expected_delay in [10, 20, 40, 40, 40] {
        let attempt = lifecycle.snapshot().wireless.attempt.unwrap();
        let effects = lifecycle.apply(ListenerEvent::BindFailed {
            route: ListenerRoute::Wireless,
            attempt,
        });
        assert!(effects.iter().any(|effect| matches!(
            effect,
            ListenerEffect::ArmTimer { delay_ms, .. } if *delay_ms == expected_delay
        )));
        let timer = lifecycle.snapshot().wireless.retry_timer.unwrap();
        lifecycle.apply(ListenerEvent::TimerFired {
            route: ListenerRoute::Wireless,
            token: timer,
        });
    }
    assert_eq!(lifecycle.snapshot().wireless.backoff_step, 3);
}

#[test]
fn configuration_and_identifier_space_are_bounded() {
    assert_eq!(
        ListenerLifecycleConfig::new(true, &[]),
        Err(ListenerLifecycleConfigError::EmptyBackoff)
    );
    assert_eq!(
        ListenerLifecycleConfig::new(true, &[20, 10]),
        Err(ListenerLifecycleConfigError::BackoffNotMonotonic { index: 1 })
    );
    let mut lifecycle = ScListenerLifecycle::with_operation_seed(config(true), u64::MAX).unwrap();
    let effects = lifecycle.apply(ListenerEvent::AppStarted);
    assert!(effects.iter().any(|effect| matches!(
        effect,
        ListenerEffect::StartListener {
            route: ListenerRoute::Wired,
            attempt,
            ..
        } if attempt.get() == u64::MAX
    )));
    lifecycle.apply(ListenerEvent::WirelessEndpointAvailable {
        generation: ListenerEndpointGeneration::new(1),
    });
    assert_eq!(lifecycle.snapshot().wireless.phase, ListenerPhase::Stopped);
}
