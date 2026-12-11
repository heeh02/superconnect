use super::support::Pair;
use crate::session::UiEvent;
use superconnect_core::admission::{AUTHENTICATION_TIMEOUT_MS, PAIRING_TIMEOUT_MS};
use superconnect_core::session::{SessionGeneration, TimerToken};

fn handshake_timers(events: &[UiEvent]) -> Vec<(SessionGeneration, TimerToken, u64)> {
    events
        .iter()
        .filter_map(|event| match event {
            UiEvent::ArmHandshakeTimer {
                generation,
                token,
                timeout_ms,
            } => Some((*generation, *token, *timeout_ms)),
            _ => None,
        })
        .collect()
}

fn was_rearmed(
    events: &[UiEvent],
    generation: SessionGeneration,
    token: TimerToken,
    timeout_ms: u64,
) -> bool {
    events.windows(2).any(|window| {
        matches!(
            (&window[0], &window[1]),
            (
                UiEvent::CancelHandshakeTimer {
                    generation: cancelled_generation,
                    token: cancelled_token
                },
                UiEvent::ArmHandshakeTimer {
                    generation: armed_generation,
                    token: armed_token,
                    timeout_ms: armed_timeout
                }
            ) if *cancelled_generation == generation
                && *cancelled_token == token
                && *armed_generation == generation
                && *armed_token == token
                && *armed_timeout == timeout_ms
        )
    })
}

#[test]
fn source_uses_pairing_budget_until_valid_hello_ack_then_auth_budget() {
    let mut pair = Pair::new(7, 70);
    pair.start();

    let source_initial = handshake_timers(&pair.source_events);
    assert_eq!(source_initial.len(), 1);
    let (generation, token, timeout_ms) = source_initial[0];
    assert_eq!(generation.get(), 7);
    assert_eq!(timeout_ms, PAIRING_TIMEOUT_MS);

    let receiver_initial = handshake_timers(&pair.receiver_events);
    assert_eq!(receiver_initial.len(), 1);
    let (receiver_generation, receiver_token, receiver_timeout) = receiver_initial[0];
    assert_eq!(receiver_generation.get(), 70);
    assert_eq!(receiver_timeout, AUTHENTICATION_TIMEOUT_MS);

    pair.pump(false);
    let receiver_waiting = handshake_timers(&pair.receiver_events);
    assert_eq!(
        receiver_waiting
            .iter()
            .map(|(_, _, timeout)| *timeout)
            .collect::<Vec<_>>(),
        [AUTHENTICATION_TIMEOUT_MS, PAIRING_TIMEOUT_MS]
    );
    assert!(receiver_waiting
        .iter()
        .all(
            |(generation, timer, _)| *generation == receiver_generation && *timer == receiver_token
        ));

    assert!(was_rearmed(
        &pair.receiver_events,
        receiver_generation,
        receiver_token,
        PAIRING_TIMEOUT_MS
    ));

    let (approval_generation, operation) = pair.pairing_request().expect("fixture consent prompt");
    pair.approve(approval_generation, operation, true);
    pair.pump(false);
    assert!(pair.ready());

    let source_after_ack = handshake_timers(&pair.source_events);
    assert_eq!(
        source_after_ack
            .iter()
            .map(|(_, _, timeout)| *timeout)
            .collect::<Vec<_>>(),
        [PAIRING_TIMEOUT_MS, AUTHENTICATION_TIMEOUT_MS]
    );
    assert!(source_after_ack
        .iter()
        .all(|(armed_generation, timer, _)| *armed_generation == generation && *timer == token));
    assert!(was_rearmed(
        &pair.source_events,
        generation,
        token,
        AUTHENTICATION_TIMEOUT_MS
    ));
}
