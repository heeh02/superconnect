use std::collections::{BTreeMap, BTreeSet};

use serde_json::Value;
use superconnect_core::admission::{
    AdmissionConfigError, AdmissionEffect, AdmissionEvent, OwnerId, ScAdmission, TimerKind,
    TimerToken, MAX_PENDING_LIMIT,
};

fn owner(value: u64) -> OwnerId {
    OwnerId::new(value)
}

fn project_legacy(effect: &AdmissionEffect) -> Option<String> {
    match effect {
        AdmissionEffect::ArmTimer {
            owner,
            kind: TimerKind::Authentication,
            timeout_ms,
            ..
        } => Some(format!("startAuthTimer:{}:{timeout_ms}", owner.get())),
        AdmissionEffect::ArmTimer {
            owner,
            kind: TimerKind::Pairing,
            timeout_ms,
            ..
        } => Some(format!("startPairingTimer:{}:{timeout_ms}", owner.get())),
        AdmissionEffect::Claim { owner } => Some(format!("claim:{}", owner.get())),
        AdmissionEffect::RejectBusy { owner } => Some(format!("rejectBusy:{}", owner.get())),
        AdmissionEffect::RejectCapacity { owner } => {
            Some(format!("rejectCapacity:{}", owner.get()))
        }
        AdmissionEffect::Close { owner } => Some(format!("close:{}", owner.get())),
        AdmissionEffect::CancelTimer { .. }
        | AdmissionEffect::PendingReleased { .. }
        | AdmissionEffect::ActiveReleased { .. } => None,
    }
}

#[test]
fn replays_shared_session_admission_contract() {
    let vectors: Value = serde_json::from_str(include_str!(
        "../../shared/lifecycle/session-admission-vectors.json"
    ))
    .unwrap();
    let max_pending = vectors["maxPending"].as_u64().unwrap() as usize;

    for case in vectors["cases"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let mut admission = ScAdmission::new(max_pending).unwrap();
        let mut latest_tokens = BTreeMap::new();
        let mut actual_actions = Vec::new();

        for event in case["events"].as_array().unwrap() {
            let id = owner(event["id"].as_u64().unwrap());
            let event = match event["type"].as_str().unwrap() {
                "accepted" => AdmissionEvent::Accepted { owner: id },
                "pairingPrompt" => AdmissionEvent::PairingPrompt { owner: id },
                "authenticated" => AdmissionEvent::Authenticated { owner: id },
                "timedOut" => AdmissionEvent::TimedOut {
                    owner: id,
                    token: latest_tokens
                        .get(&id)
                        .copied()
                        .unwrap_or(TimerToken::INVALID),
                },
                "closed" => AdmissionEvent::Closed { owner: id },
                kind => panic!("unknown event {kind}"),
            };
            for effect in admission.apply(event) {
                if let AdmissionEffect::ArmTimer { owner, token, .. } = effect {
                    latest_tokens.insert(owner, token);
                }
                if let Some(action) = project_legacy(&effect) {
                    actual_actions.push(action);
                }
            }
        }

        let expected_actions: Vec<_> = case["expectedActions"]
            .as_array()
            .unwrap()
            .iter()
            .map(|value| value.as_str().unwrap().to_owned())
            .collect();
        let expected_pending: Vec<_> = case["expectedPending"]
            .as_array()
            .unwrap()
            .iter()
            .map(|value| owner(value.as_u64().unwrap()))
            .collect();
        let expected_active = case["expectedActive"].as_u64().map(owner);

        assert_eq!(actual_actions, expected_actions, "actions: {name}");
        assert_eq!(
            admission.pending_owners(),
            expected_pending,
            "pending: {name}"
        );
        assert_eq!(admission.active_owner(), expected_active, "active: {name}");
    }
}

#[test]
fn duplicate_accept_is_idempotent_and_capacity_is_a_hard_bound() {
    let mut admission = ScAdmission::new(2).unwrap();
    let first = admission.apply(AdmissionEvent::Accepted { owner: owner(1) });
    assert_eq!(first.len(), 1);
    assert!(matches!(first[0], AdmissionEffect::ArmTimer { .. }));
    assert!(admission
        .apply(AdmissionEvent::Accepted { owner: owner(1) })
        .is_empty());
    admission.apply(AdmissionEvent::Accepted { owner: owner(2) });
    assert_eq!(
        admission.apply(AdmissionEvent::Accepted { owner: owner(3) }),
        vec![AdmissionEffect::RejectCapacity { owner: owner(3) }]
    );
    assert_eq!(admission.pending_owners(), vec![owner(1), owner(2)]);
}

#[test]
fn pairing_replaces_the_exact_auth_timer() {
    let mut admission = ScAdmission::new(1).unwrap();
    let auth_token = match admission.apply(AdmissionEvent::Accepted { owner: owner(8) })[0] {
        AdmissionEffect::ArmTimer { token, .. } => token,
        ref effect => panic!("unexpected effect {effect:?}"),
    };
    let effects = admission.apply(AdmissionEvent::PairingPrompt { owner: owner(8) });
    let pairing_token = match effects[1] {
        AdmissionEffect::ArmTimer {
            owner: effect_owner,
            token,
            kind: TimerKind::Pairing,
            timeout_ms: 75_000,
        } if effect_owner == owner(8) => token,
        ref effect => panic!("unexpected effect {effect:?}"),
    };
    assert_eq!(
        effects[0],
        AdmissionEffect::CancelTimer {
            owner: owner(8),
            token: auth_token
        }
    );
    assert!(pairing_token > auth_token);
    assert!(admission
        .apply(AdmissionEvent::TimedOut {
            owner: owner(8),
            token: auth_token,
        })
        .is_empty());
    assert_eq!(admission.timer_token(owner(8)), Some(pairing_token));
    assert!(admission
        .apply(AdmissionEvent::PairingPrompt { owner: owner(8) })
        .is_empty());
    assert_eq!(admission.timer_token(owner(8)), Some(pairing_token));
}

#[test]
fn stale_timer_and_owner_id_reuse_cannot_close_a_new_session() {
    let mut admission = ScAdmission::new(1).unwrap();
    let first_token = match admission.apply(AdmissionEvent::Accepted { owner: owner(4) })[0] {
        AdmissionEffect::ArmTimer { token, .. } => token,
        _ => unreachable!(),
    };
    admission.apply(AdmissionEvent::Closed { owner: owner(4) });
    let second_token = match admission.apply(AdmissionEvent::Accepted { owner: owner(4) })[0] {
        AdmissionEffect::ArmTimer { token, .. } => token,
        _ => unreachable!(),
    };
    assert!(second_token > first_token);
    assert!(admission
        .apply(AdmissionEvent::TimedOut {
            owner: owner(99),
            token: second_token,
        })
        .is_empty());
    assert!(admission
        .apply(AdmissionEvent::TimedOut {
            owner: owner(4),
            token: first_token,
        })
        .is_empty());
    assert_eq!(admission.pending_owners(), vec![owner(4)]);
    assert_eq!(
        admission.apply(AdmissionEvent::TimedOut {
            owner: owner(4),
            token: second_token,
        }),
        vec![
            AdmissionEffect::Close { owner: owner(4) },
            AdmissionEffect::PendingReleased { owner: owner(4) },
        ]
    );
}

#[test]
fn pending_close_and_active_close_are_structurally_distinct() {
    let mut admission = ScAdmission::new(2).unwrap();
    admission.apply(AdmissionEvent::Accepted { owner: owner(1) });
    admission.apply(AdmissionEvent::Accepted { owner: owner(2) });
    admission.apply(AdmissionEvent::Authenticated { owner: owner(1) });

    let pending_effects = admission.apply(AdmissionEvent::Closed { owner: owner(2) });
    assert!(matches!(
        pending_effects.as_slice(),
        [
            AdmissionEffect::CancelTimer { owner: effect_owner, .. },
            AdmissionEffect::PendingReleased { owner: released }
        ] if *effect_owner == owner(2) && *released == owner(2)
    ));
    assert!(!pending_effects
        .iter()
        .any(|effect| matches!(effect, AdmissionEffect::ActiveReleased { .. })));
    assert_eq!(admission.active_owner(), Some(owner(1)));

    assert_eq!(
        admission.apply(AdmissionEvent::Closed { owner: owner(1) }),
        vec![AdmissionEffect::ActiveReleased { owner: owner(1) }]
    );
    assert_eq!(admission.active_owner(), None);
}

#[test]
fn authentication_race_has_one_claim_and_rejects_the_loser() {
    let mut admission = ScAdmission::new(2).unwrap();
    let owner_10_token = match admission.apply(AdmissionEvent::Accepted { owner: owner(10) })[0] {
        AdmissionEffect::ArmTimer { token, .. } => token,
        _ => unreachable!(),
    };
    let owner_11_token = match admission.apply(AdmissionEvent::Accepted { owner: owner(11) })[0] {
        AdmissionEffect::ArmTimer { token, .. } => token,
        _ => unreachable!(),
    };
    let winner = admission.apply(AdmissionEvent::Authenticated { owner: owner(11) });
    assert!(admission
        .apply(AdmissionEvent::Accepted { owner: owner(11) })
        .is_empty());
    let loser = admission.apply(AdmissionEvent::Authenticated { owner: owner(10) });
    assert_eq!(
        winner,
        vec![
            AdmissionEffect::CancelTimer {
                owner: owner(11),
                token: owner_11_token,
            },
            AdmissionEffect::Claim { owner: owner(11) },
        ]
    );
    assert_eq!(
        loser,
        vec![
            AdmissionEffect::CancelTimer {
                owner: owner(10),
                token: owner_10_token,
            },
            AdmissionEffect::RejectBusy { owner: owner(10) },
        ]
    );
    assert_eq!(admission.active_owner(), Some(owner(11)));
    assert!(admission.pending_owners().is_empty());
}

#[test]
fn rejects_unbounded_pending_configuration() {
    assert_eq!(ScAdmission::new(0), Err(AdmissionConfigError::ZeroCapacity));
    assert_eq!(
        ScAdmission::new(MAX_PENDING_LIMIT + 1),
        Err(AdmissionConfigError::CapacityTooLarge {
            requested: MAX_PENDING_LIMIT + 1,
            maximum: MAX_PENDING_LIMIT,
        })
    );
}

#[test]
fn randomized_event_sequences_preserve_admission_invariants() {
    let mut admission = ScAdmission::new(4).unwrap();
    let mut known_tokens = BTreeMap::<OwnerId, TimerToken>::new();
    let mut random = 0x9e37_79b9_7f4a_7c15_u64;

    for _ in 0..20_000 {
        random = random
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1);
        let id = owner((random >> 8) % 16);
        let event = match random % 5 {
            0 => AdmissionEvent::Accepted { owner: id },
            1 => AdmissionEvent::PairingPrompt { owner: id },
            2 => AdmissionEvent::Authenticated { owner: id },
            3 => AdmissionEvent::Closed { owner: id },
            _ => AdmissionEvent::TimedOut {
                owner: id,
                token: if random & 0x80 == 0 {
                    known_tokens
                        .get(&id)
                        .copied()
                        .unwrap_or(TimerToken::INVALID)
                } else {
                    TimerToken::new(random | 1)
                },
            },
        };
        for effect in admission.apply(event) {
            if let AdmissionEffect::ArmTimer { owner, token, .. } = effect {
                known_tokens.insert(owner, token);
            }
        }

        assert!(admission.pending_len() <= 4);
        if let Some(active) = admission.active_owner() {
            assert!(!admission.pending_owners().contains(&active));
        }
        let tokens: BTreeSet<_> = admission.pending_timer_tokens().collect();
        assert_eq!(tokens.len(), admission.pending_len());
        assert!(!tokens.contains(&TimerToken::INVALID));
    }
}
