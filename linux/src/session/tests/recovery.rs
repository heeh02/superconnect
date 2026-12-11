use super::support::{has_ready, Pair};
use crate::credentials::{Credentials, Identity};
use crate::session::UiEvent;
use std::sync::Arc;
use superconnect_core::session::SessionFatalReason;

fn exercise_interrupted_enrollment_recovery(linux_is_source: bool) {
    let mut interrupted = Pair::new(7, 70);
    let old_linux_id = if linux_is_source {
        interrupted.source_identity.peer_id().to_owned()
    } else {
        interrupted.receiver_identity.peer_id().to_owned()
    };

    // Core's current responder effect order persists its candidate before submitting auth_ack.
    // A failed write can have ambiguous delivery, so this test expects asymmetric retained state;
    // it does not treat that inherited Core behavior as fixed or delete either credential.
    assert!(interrupted.fail_responder_final_ack());
    interrupted.pump(false);
    assert!(!interrupted.ready());
    assert!(!has_ready(&interrupted.source_events));
    assert!(!has_ready(&interrupted.receiver_events));
    assert!(interrupted.load_receiver_secret().is_some());
    assert!(interrupted.load_source_secret().is_none());

    // Simulate the interrupted socket being closed while both original identities are retained.
    let output = interrupted.source.transport_closed(|_| Ok(()));
    interrupted.source_events.extend(output.events);
    let output = interrupted.receiver.transport_closed(|_| Ok(()));
    interrupted.receiver_events.extend(output.events);
    interrupted.source_to_receiver.clear();
    interrupted.receiver_to_source.clear();
    assert_eq!(interrupted.admission.lock().unwrap().pending_len(), 0);
    assert_eq!(interrupted.admission.lock().unwrap().active_owner(), None);

    let mut same_identity = Pair::from_existing(
        8,
        71,
        interrupted.source_identity.clone(),
        interrupted.receiver_identity.clone(),
        interrupted.source_credentials.clone(),
        interrupted.receiver_credentials.clone(),
        interrupted.admission.clone(),
    );
    same_identity.start();
    same_identity.pump(false);

    // The responder's retained secret makes HELLO_ACK say pairing is complete, while the
    // initiator has no stored secret because its final auth_ack never arrived. Core fails closed.
    assert!(!same_identity.ready());
    assert!(same_identity.source.is_closed());
    assert!(!has_ready(&same_identity.source_events));
    assert!(!has_ready(&same_identity.receiver_events));
    assert!(same_identity.source_events.iter().any(|event| matches!(
        event,
        UiEvent::Fatal(SessionFatalReason::CredentialUnavailable)
    )));
    assert!(same_identity.pairing_request().is_none());
    assert!(same_identity.load_receiver_secret().is_some());
    assert!(same_identity.load_source_secret().is_none());
    assert_eq!(same_identity.admission.lock().unwrap().pending_len(), 0);

    // Recovery is the product's explicit private-ephemeral boundary: a fresh Linux app identity
    // and empty Linux credential owner require a new approval, then establish a new Core pairing.
    let fresh_identity = Arc::new(Identity::generate().unwrap());
    assert_ne!(fresh_identity.peer_id(), old_linux_id);
    let fresh_credentials = Arc::new(Credentials::default());
    let mut recovered = if linux_is_source {
        Pair::from_existing(
            9,
            72,
            fresh_identity,
            interrupted.receiver_identity.clone(),
            fresh_credentials,
            interrupted.receiver_credentials.clone(),
            interrupted.admission.clone(),
        )
    } else {
        Pair::from_existing(
            9,
            72,
            interrupted.source_identity.clone(),
            fresh_identity,
            interrupted.source_credentials.clone(),
            fresh_credentials,
            interrupted.admission.clone(),
        )
    };
    recovered.start();
    recovered.pump(false);
    assert!(!recovered.ready());
    let (generation, operation) = recovered
        .pairing_request()
        .expect("fresh identity requires new consent");
    recovered.approve(generation, operation, true);
    recovered.pump(false);

    assert!(recovered.ready());
    assert!(recovered.both_ready_events());
    assert_ne!(
        if linux_is_source {
            recovered.source_identity.peer_id()
        } else {
            recovered.receiver_identity.peer_id()
        },
        old_linux_id,
    );
    let source_secret = recovered.load_source_secret().unwrap();
    let receiver_secret = recovered.load_receiver_secret().unwrap();
    assert_eq!(*source_secret, *receiver_secret);
}

#[test]
fn linux_source_restart_with_fresh_identity_recovers_interrupted_first_pairing() {
    exercise_interrupted_enrollment_recovery(true);
}

#[test]
fn linux_receiver_restart_with_fresh_identity_recovers_interrupted_first_pairing() {
    exercise_interrupted_enrollment_recovery(false);
}
