use std::io;

use super::support::{drain_batch, has_ready, Pair};
use crate::session::{DriverError, UiEvent};
use superconnect_core::session::{
    decode_session_hello_wire_v1, encode_session_hello_wire_v1, SessionGeneration,
    SessionHelloWireKindV1,
};
use superconnect_core::{
    decode_auth_wire_v1, encode_auth_wire_v1, encode_frame, AuthWireMessageV1,
};

#[test]
fn stale_approval_is_inert_and_declined_pairing_never_persists() {
    let mut pair = Pair::new(7, 70);
    pair.start();
    pair.pump(false);
    let (generation, operation) = pair.pairing_request().unwrap();

    let stale = SessionGeneration::new(generation.get() + 1);
    let output = pair
        .receiver
        .approve_pairing(stale, operation, true, |_| Ok(()));
    assert_eq!(output.error, Some(DriverError::StaleApproval));
    assert!(!pair.receiver.is_ready());
    assert_eq!(pair.admission.lock().unwrap().pending_len(), 1);

    pair.approve(generation, operation, false);
    pair.pump(false);
    assert!(pair.receiver.is_closed());
    assert!(!pair.ready());
    assert!(!has_ready(&pair.source_events));
    assert!(!has_ready(&pair.receiver_events));
    assert!(pair.load_source_secret().is_none());
    assert!(pair.load_receiver_secret().is_none());
    assert_eq!(pair.admission.lock().unwrap().pending_len(), 0);
    assert_eq!(pair.admission.lock().unwrap().active_owner(), None);
}

#[test]
fn invalid_peer_identity_in_canonical_hello_is_rejected() {
    let mut pair = Pair::new(7, 70);
    pair.start();
    let original = pair.source_to_receiver.pop_front().unwrap();
    let hello = decode_session_hello_wire_v1(&original[6..]).unwrap();
    assert_eq!(hello.kind, SessionHelloWireKindV1::Hello);
    let mut invalid = hello;
    invalid.peer_id = "bad|peer".to_owned();
    let json = encode_session_hello_wire_v1(invalid).unwrap();
    let mut frame = vec![0; 6 + json.len()];
    encode_frame(0, 0, json.as_bytes(), &mut frame).unwrap();
    pair.deliver_to_receiver(&frame, false);

    assert!(pair.receiver.is_closed());
    assert!(pair.receiver.peer_info().is_none());
    assert!(!has_ready(&pair.receiver_events));
    assert_eq!(pair.admission.lock().unwrap().active_owner(), None);
}

#[test]
fn wrong_direction_auth_proof_is_rejected_before_credential_commit() {
    let mut pair = Pair::new(7, 70);
    pair.start();
    pair.pump(false);
    let (generation, operation) = pair.pairing_request().unwrap();
    pair.approve(generation, operation, true);

    // HELLO_ACK and pair_secret are coalesced. The Source must first defer OpenEnrollment,
    // then process the next Core frame and open the canonical envelope.
    let response = drain_batch(&mut pair.receiver_to_source).unwrap();
    pair.deliver_to_source(&response);
    let auth = pair.source_to_receiver.pop_front().unwrap();
    let message = decode_auth_wire_v1(&auth[6..]).unwrap();
    let AuthWireMessageV1::Auth {
        mut proof,
        challenge,
    } = message
    else {
        panic!("expected Core auth message");
    };
    proof[0] ^= 0x80;
    let json = encode_auth_wire_v1(AuthWireMessageV1::Auth { proof, challenge }).unwrap();
    let mut tampered = vec![0; 6 + json.len()];
    encode_frame(0, 0, json.as_bytes(), &mut tampered).unwrap();
    pair.deliver_to_receiver(&tampered, false);

    assert!(pair.receiver.is_closed());
    assert!(!pair.receiver.is_ready());
    assert!(!has_ready(&pair.source_events));
    assert!(!has_ready(&pair.receiver_events));
    assert!(pair.load_receiver_secret().is_none());
    assert_eq!(pair.admission.lock().unwrap().active_owner(), None);
}

#[test]
fn failed_final_auth_ack_write_never_reports_ready() {
    let mut pair = Pair::new(7, 70);
    pair.start();
    pair.pump(false);
    let (generation, operation) = pair.pairing_request().unwrap();
    pair.approve(generation, operation, true);
    let response = drain_batch(&mut pair.receiver_to_source).unwrap();
    pair.deliver_to_source(&response);
    let auth = pair.source_to_receiver.pop_front().unwrap();

    let mut ack_write_failed = false;
    let output = {
        let (receiver, to_source) = (&mut pair.receiver, &mut pair.receiver_to_source);
        receiver.receive(&auth, |frame| {
            if frame
                .get(6..)
                .is_some_and(|payload| payload.starts_with(br#"{"type":"auth_ack""#))
            {
                ack_write_failed = true;
                return Err(io::Error::other("fixture final-ack write failure"));
            }
            to_source.push_back(frame.to_vec());
            Ok(())
        })
    };
    assert!(ack_write_failed);
    assert_eq!(output.error, Some(DriverError::TransportWrite));
    pair.receiver_events.extend(output.events);
    assert!(pair.receiver_events.iter().any(|event| matches!(
        event,
        UiEvent::Fatal(superconnect_core::session::SessionFatalReason::FinalAckFailed)
    )));
    assert!(!pair.receiver.is_ready());
    assert!(!pair.source.is_ready());
    assert!(!has_ready(&pair.source_events));
    assert!(!has_ready(&pair.receiver_events));
    // Current Core asks the responder to persist before sending auth_ack; that write failed later.
    assert!(pair.load_receiver_secret().is_some());
    assert!(pair.load_source_secret().is_none());
}
