use std::mem::{align_of, offset_of, size_of};
use std::ptr;

use superconnect_core::*;

const GENERATION: u64 = 41;
const LOCAL_KEY: u64 = 60;
const LOCAL_IDENTITY: &[u8] = b"local-peer";
const PEER_IDENTITY: &[u8] = b"peer-device";

struct Handle(*mut ScSessionV1);

impl Handle {
    fn raw(&self) -> *mut ScSessionV1 {
        self.0
    }
}

impl Drop for Handle {
    fn drop(&mut self) {
        assert_eq!(unsafe { sc_session_free_v1(self.0) }, SC_OK);
        self.0 = ptr::null_mut();
    }
}

fn identity(bytes: &[u8]) -> ScSessionPeerIdentityV1 {
    assert!(bytes.len() <= SC_SESSION_MAX_PEER_IDENTITY_BYTES_V1 as usize);
    let mut identity = ScSessionPeerIdentityV1 {
        length: bytes.len() as u32,
        ..ScSessionPeerIdentityV1::default()
    };
    identity.bytes[..bytes.len()].copy_from_slice(bytes);
    identity
}

fn config(side: u32, media_role: u32, origin: u32, first_operation_id: u64) -> ScSessionConfigV1 {
    ScSessionConfigV1 {
        struct_size: size_of::<ScSessionConfigV1>() as u32,
        api_version: SC_API_VERSION_V1,
        generation: GENERATION,
        first_operation_id,
        local_enrollment_key: LOCAL_KEY,
        side,
        media_role,
        origin,
        reserved0: 0,
        local_identity: identity(LOCAL_IDENTITY),
        reserved1: 0,
        reserved2: 0,
    }
}

fn new_handle(config: &ScSessionConfigV1) -> Handle {
    let mut output = ptr::null_mut();
    assert_eq!(unsafe { sc_session_new_v1(config, &mut output) }, SC_OK);
    assert!(!output.is_null());
    Handle(output)
}

fn base_event(event_type: u32) -> ScSessionEventV1 {
    ScSessionEventV1 {
        struct_size: size_of::<ScSessionEventV1>() as u32,
        api_version: SC_API_VERSION_V1,
        event_type,
        credential_state: SC_SESSION_CREDENTIAL_NONE,
        presence: SC_SESSION_FIELD_GENERATION,
        generation: GENERATION,
        operation: 0,
        timer_token: 0,
        admission_claim: 0,
        credential: 0,
        candidate_credential: 0,
        challenge: 0,
        local_challenge: 0,
        peer_challenge: 0,
        proof: 0,
        envelope: 0,
        local_enrollment_key: 0,
        peer_enrollment_key: 0,
        auth_version: 0,
        enrollment: 0,
        approved: 0,
        valid: 0,
        success: 0,
        reserved0: [0; 2],
        peer_identity: ScSessionPeerIdentityV1::default(),
        reserved1: 0,
        reserved2: 0,
    }
}

fn with_operation(event_type: u32, operation: u64) -> ScSessionEventV1 {
    let mut event = base_event(event_type);
    event.presence |= SC_SESSION_FIELD_OPERATION;
    event.operation = operation;
    event
}

fn peer_event(event_type: u32) -> ScSessionEventV1 {
    let mut event = base_event(event_type);
    event.presence |= SC_SESSION_FIELD_IDENTITY;
    event.peer_identity = identity(PEER_IDENTITY);
    event
}

fn apply_raw(
    handle: *mut ScSessionV1,
    event: *const ScSessionEventV1,
    effects: *mut ScSessionEffectV1,
    capacity: u32,
    written: *mut u32,
    needed: *mut u32,
) -> i32 {
    unsafe { sc_session_apply_v1(handle, event, effects, capacity, written, needed) }
}

fn apply(
    handle: &Handle,
    event: &ScSessionEventV1,
) -> (u32, [ScSessionEffectV1; SC_SESSION_MAX_EFFECTS_V1 as usize]) {
    let mut effects = [ScSessionEffectV1::default(); SC_SESSION_MAX_EFFECTS_V1 as usize];
    let mut written = u32::MAX;
    let mut needed = u32::MAX;
    assert_eq!(
        apply_raw(
            handle.raw(),
            event,
            effects.as_mut_ptr(),
            effects.len() as u32,
            &mut written,
            &mut needed,
        ),
        SC_OK
    );
    assert_eq!(needed, SC_SESSION_MAX_EFFECTS_V1);
    (written, effects)
}

fn snapshot(handle: &Handle) -> ScSessionSnapshotV1 {
    let mut output = ScSessionSnapshotV1 {
        struct_size: size_of::<ScSessionSnapshotV1>() as u32,
        api_version: SC_API_VERSION_V1,
        ..ScSessionSnapshotV1::default()
    };
    assert_eq!(
        unsafe { sc_session_snapshot_v1(handle.raw(), &mut output) },
        SC_OK
    );
    output
}

fn assert_effect(effect: ScSessionEffectV1, effect_type: u32, presence: u64) -> ScSessionEffectV1 {
    assert_eq!(effect.struct_size, size_of::<ScSessionEffectV1>() as u32);
    assert_eq!(effect.api_version, SC_API_VERSION_V1);
    assert_eq!(effect.effect_type, effect_type);
    assert_eq!(effect.presence, presence);
    assert_eq!(effect.reserved0, 0);
    assert_eq!(effect.reserved1, 0);
    assert_eq!(effect.reserved2, 0);
    for (field, value) in [
        (SC_SESSION_FIELD_GENERATION, effect.generation),
        (SC_SESSION_FIELD_OPERATION, effect.operation),
        (SC_SESSION_FIELD_TIMER_TOKEN, effect.timer_token),
        (SC_SESSION_FIELD_ADMISSION_CLAIM, effect.admission_claim),
        (SC_SESSION_FIELD_CREDENTIAL, effect.credential),
        (
            SC_SESSION_FIELD_CANDIDATE_CREDENTIAL,
            effect.candidate_credential,
        ),
        (SC_SESSION_FIELD_CHALLENGE, effect.challenge),
        (SC_SESSION_FIELD_LOCAL_CHALLENGE, effect.local_challenge),
        (SC_SESSION_FIELD_PEER_CHALLENGE, effect.peer_challenge),
        (SC_SESSION_FIELD_PROOF, effect.proof),
        (SC_SESSION_FIELD_ENVELOPE, effect.envelope),
        (
            SC_SESSION_FIELD_LOCAL_ENROLLMENT_KEY,
            effect.local_enrollment_key,
        ),
        (
            SC_SESSION_FIELD_PEER_ENROLLMENT_KEY,
            effect.peer_enrollment_key,
        ),
    ] {
        assert_eq!(effect.presence & field != 0, value != 0);
    }
    assert_eq!(
        effect.presence & SC_SESSION_FIELD_IDENTITY != 0,
        effect.identity.length != 0
    );
    assert!(effect.identity.length <= 128);
    assert!(effect.identity.bytes[effect.identity.length as usize..]
        .iter()
        .all(|byte| *byte == 0));
    if effect.presence & SC_SESSION_FIELD_AUTH_VERSION == 0 {
        assert_eq!(effect.auth_version, 0);
    }
    effect
}

fn start(handle: &Handle, first_operation: u64) {
    let (written, effects) = apply(handle, &base_event(SC_SESSION_EVENT_START));
    assert_eq!(written, 2);
    let open = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_OPEN_TRANSPORT,
        SC_SESSION_FIELD_OPERATION,
    );
    assert_eq!(open.operation, first_operation);
    let timer = assert_effect(
        effects[1],
        SC_SESSION_EFFECT_ARM_HANDSHAKE_TIMER,
        SC_SESSION_FIELD_TIMER_TOKEN,
    );
    assert_eq!(timer.timer_token, first_operation + 1);
}

fn transport_opened(handle: &Handle, operation: u64) -> (u32, [ScSessionEffectV1; 8]) {
    apply(
        handle,
        &with_operation(SC_SESSION_EVENT_TRANSPORT_OPENED, operation),
    )
}

#[test]
fn fixed_width_layout_and_discriminants_match_the_c_contract() {
    assert_eq!(SC_SESSION_MAX_EFFECTS_V1, 8);
    assert_eq!(SC_SESSION_MAX_PEER_IDENTITY_BYTES_V1, 128);
    assert_eq!(size_of::<ScSessionPeerIdentityV1>(), 132);
    assert_eq!(align_of::<ScSessionPeerIdentityV1>(), 4);
    assert_eq!(offset_of!(ScSessionPeerIdentityV1, bytes), 4);

    assert_eq!(size_of::<ScSessionConfigV1>(), 192);
    assert_eq!(align_of::<ScSessionConfigV1>(), 8);
    assert_eq!(offset_of!(ScSessionConfigV1, generation), 8);
    assert_eq!(offset_of!(ScSessionConfigV1, local_identity), 48);
    assert_eq!(offset_of!(ScSessionConfigV1, reserved2), 184);

    assert_eq!(size_of::<ScSessionEventV1>(), 280);
    assert_eq!(align_of::<ScSessionEventV1>(), 8);
    assert_eq!(offset_of!(ScSessionEventV1, presence), 16);
    assert_eq!(offset_of!(ScSessionEventV1, generation), 24);
    assert_eq!(offset_of!(ScSessionEventV1, auth_version), 128);
    assert_eq!(offset_of!(ScSessionEventV1, peer_identity), 136);
    assert_eq!(offset_of!(ScSessionEventV1, reserved2), 272);

    assert_eq!(size_of::<ScSessionEffectV1>(), 280);
    assert_eq!(align_of::<ScSessionEffectV1>(), 8);
    assert_eq!(offset_of!(ScSessionEffectV1, presence), 16);
    assert_eq!(offset_of!(ScSessionEffectV1, generation), 24);
    assert_eq!(offset_of!(ScSessionEffectV1, identity), 136);

    assert_eq!(size_of::<ScSessionSnapshotV1>(), 208);
    assert_eq!(align_of::<ScSessionSnapshotV1>(), 8);
    assert_eq!(offset_of!(ScSessionSnapshotV1, phase), 32);
    assert_eq!(offset_of!(ScSessionSnapshotV1, local_identity), 64);

    assert_eq!(SC_SESSION_SIDE_INITIATOR, 1);
    assert_eq!(SC_SESSION_SIDE_RESPONDER, 2);
    assert_eq!(SC_SESSION_ORIGIN_TRUSTED_LOCAL, 1);
    assert_eq!(SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED, 2);
    assert_eq!(SC_SESSION_MEDIA_ROLE_HOST, 1);
    assert_eq!(SC_SESSION_MEDIA_ROLE_RECEIVER, 2);
    assert_eq!(SC_SESSION_PHASE_IDLE, 0);
    assert_eq!(SC_SESSION_PHASE_FATAL, 13);
    assert_eq!(SC_SESSION_EVENT_START, 1);
    assert_eq!(SC_SESSION_EVENT_TIMER_FIRED, 25);
    assert_eq!(SC_SESSION_EFFECT_OPEN_TRANSPORT, 1);
    assert_eq!(SC_SESSION_EFFECT_NOTIFY_FATAL, 28);
    assert_eq!(SC_SESSION_FATAL_AUTHENTICATION_REQUIRED, 1);
    assert_eq!(SC_SESSION_FATAL_FINAL_ACK_FAILED, 10);
    assert_eq!(SC_SESSION_FATAL_PAIRING_REJECTED, 11);
    assert_eq!(SC_SESSION_FATAL_PROTOCOL_VIOLATION, 12);
}

#[test]
fn insufficient_capacity_reports_eight_and_never_advances() {
    let handle = new_handle(&config(
        SC_SESSION_SIDE_INITIATOR,
        SC_SESSION_MEDIA_ROLE_HOST,
        SC_SESSION_ORIGIN_TRUSTED_LOCAL,
        10,
    ));
    let event = base_event(SC_SESSION_EVENT_START);
    let sentinel = ScSessionEffectV1 {
        effect_type: u32::MAX,
        ..ScSessionEffectV1::default()
    };
    let mut effects = [sentinel; 8];
    for capacity in [0, 1, 7] {
        let output = if capacity == 0 {
            ptr::null_mut()
        } else {
            effects.as_mut_ptr()
        };
        let mut written = u32::MAX;
        let mut needed = u32::MAX;
        assert_eq!(
            apply_raw(
                handle.raw(),
                &event,
                output,
                capacity,
                &mut written,
                &mut needed,
            ),
            SC_BUFFER_TOO_SMALL
        );
        assert_eq!(written, 0);
        assert_eq!(needed, 8);
        assert_eq!(effects, [sentinel; 8]);
        assert_eq!(snapshot(&handle).phase, SC_SESSION_PHASE_IDLE);
    }

    start(&handle, 10);
    assert_eq!(snapshot(&handle).phase, SC_SESSION_PHASE_TRANSPORT);
}

#[test]
fn trusted_local_initiator_keeps_side_and_media_role_orthogonal() {
    let handle = new_handle(&config(
        SC_SESSION_SIDE_INITIATOR,
        SC_SESSION_MEDIA_ROLE_RECEIVER,
        SC_SESSION_ORIGIN_TRUSTED_LOCAL,
        10,
    ));
    start(&handle, 10);
    let state = snapshot(&handle);
    assert_eq!(state.phase, SC_SESSION_PHASE_TRANSPORT);
    assert_eq!(state.side, SC_SESSION_SIDE_INITIATOR);
    assert_eq!(state.media_role, SC_SESSION_MEDIA_ROLE_RECEIVER);
    assert_eq!(state.pending_timer_count, 1);
    assert_eq!(state.pending_operation_count, 1);
    assert_eq!(state.invariants_hold, 1);

    let (written, effects) = transport_opened(&handle, 10);
    assert_eq!(written, 1);
    let hello = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_SEND_HELLO,
        SC_SESSION_FIELD_GENERATION
            | SC_SESSION_FIELD_IDENTITY
            | SC_SESSION_FIELD_AUTH_VERSION
            | SC_SESSION_FIELD_LOCAL_ENROLLMENT_KEY,
    );
    assert_eq!(hello.generation, GENERATION);
    assert_eq!(hello.auth_version, 1);
    assert_eq!(u32::from(hello.media_role), SC_SESSION_MEDIA_ROLE_RECEIVER);
    assert_eq!(hello.local_enrollment_key, LOCAL_KEY);
    assert_eq!(hello.identity, identity(LOCAL_IDENTITY));

    let hello_ack = peer_event(SC_SESSION_EVENT_PEER_HELLO_ACK);
    let (written, effects) = apply(&handle, &hello_ack);
    assert_eq!(written, 1);
    let commit = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_COMMIT_CAPABILITIES,
        SC_SESSION_FIELD_OPERATION | SC_SESSION_FIELD_IDENTITY,
    );
    assert_eq!(commit.operation, 12);
    assert_eq!(commit.identity, identity(PEER_IDENTITY));
    assert_eq!(u32::from(commit.media_role), SC_SESSION_MEDIA_ROLE_RECEIVER);

    let mut committed = with_operation(SC_SESSION_EVENT_CAPABILITIES_COMMITTED, 12);
    committed.success = 1;
    let (written, effects) = apply(&handle, &committed);
    assert_eq!(written, 2);
    let cancel = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_CANCEL_HANDSHAKE_TIMER,
        SC_SESSION_FIELD_TIMER_TOKEN,
    );
    assert_eq!(cancel.timer_token, 11);
    assert_effect(effects[1], SC_SESSION_EFFECT_NOTIFY_READY, 0);
    assert_eq!(snapshot(&handle).phase, SC_SESSION_PHASE_READY);

    let (written, effects) = apply(&handle, &base_event(SC_SESSION_EVENT_STREAMING_STARTED));
    assert_eq!(written, 1);
    assert_effect(effects[0], SC_SESSION_EFFECT_NOTIFY_STREAMING, 0);
    assert_eq!(snapshot(&handle).phase, SC_SESSION_PHASE_STREAMING);

    let (written, effects) = apply(&handle, &base_event(SC_SESSION_EVENT_CLOSE_REQUESTED));
    assert_eq!(written, 1);
    assert_effect(effects[0], SC_SESSION_EFFECT_CLOSE_TRANSPORT, 0);
    assert_eq!(snapshot(&handle).phase, SC_SESSION_PHASE_CLOSING);
    let (written, effects) = apply(&handle, &base_event(SC_SESSION_EVENT_TRANSPORT_CLOSED));
    assert_eq!(written, 1);
    assert_effect(effects[0], SC_SESSION_EFFECT_NOTIFY_CLOSED, 0);
    assert_eq!(snapshot(&handle).phase, SC_SESSION_PHASE_CLOSED);
}

#[test]
fn trusted_local_responder_claims_before_final_ack_and_releases_on_close() {
    let handle = new_handle(&config(
        SC_SESSION_SIDE_RESPONDER,
        SC_SESSION_MEDIA_ROLE_HOST,
        SC_SESSION_ORIGIN_TRUSTED_LOCAL,
        100,
    ));
    start(&handle, 100);
    assert_eq!(transport_opened(&handle, 100).0, 0);

    let (written, effects) = apply(&handle, &peer_event(SC_SESSION_EVENT_PEER_HELLO));
    assert_eq!(written, 1);
    let claim = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_CLAIM_ADMISSION,
        SC_SESSION_FIELD_OPERATION | SC_SESSION_FIELD_IDENTITY,
    );
    assert_eq!(claim.operation, 102);

    let mut claimed = with_operation(SC_SESSION_EVENT_ADMISSION_CLAIM_SUCCEEDED, 102);
    claimed.presence |= SC_SESSION_FIELD_ADMISSION_CLAIM;
    claimed.admission_claim = 900;
    let (written, effects) = apply(&handle, &claimed);
    assert_eq!(written, 1);
    let final_ack = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_SUBMIT_FINAL_HELLO_ACK,
        SC_SESSION_FIELD_OPERATION | SC_SESSION_FIELD_GENERATION | SC_SESSION_FIELD_IDENTITY,
    );
    assert_eq!(final_ack.operation, 103);
    assert_eq!(final_ack.generation, GENERATION);
    assert_eq!(u32::from(final_ack.media_role), SC_SESSION_MEDIA_ROLE_HOST);
    assert_eq!(final_ack.identity, identity(LOCAL_IDENTITY));

    let mut submitted = with_operation(SC_SESSION_EVENT_FINAL_ACK_SUBMITTED, 103);
    submitted.success = 1;
    let (written, effects) = apply(&handle, &submitted);
    assert_eq!(written, 1);
    let commit = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_COMMIT_CAPABILITIES,
        SC_SESSION_FIELD_OPERATION | SC_SESSION_FIELD_IDENTITY,
    );
    assert_eq!(commit.operation, 104);
    assert_eq!(u32::from(commit.media_role), SC_SESSION_MEDIA_ROLE_HOST);

    let mut committed = with_operation(SC_SESSION_EVENT_CAPABILITIES_COMMITTED, 104);
    committed.success = 1;
    assert_eq!(apply(&handle, &committed).0, 2);

    let (written, effects) = apply(&handle, &base_event(SC_SESSION_EVENT_CLOSE_REQUESTED));
    assert_eq!(written, 2);
    let release = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_RELEASE_ADMISSION,
        SC_SESSION_FIELD_ADMISSION_CLAIM,
    );
    assert_eq!(release.admission_claim, 900);
    assert_effect(effects[1], SC_SESSION_EFFECT_CLOSE_TRANSPORT, 0);
}

#[test]
fn mutual_auth_initiator_uses_known_credential_before_capability_commit() {
    let handle = new_handle(&config(
        SC_SESSION_SIDE_INITIATOR,
        SC_SESSION_MEDIA_ROLE_HOST,
        SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED,
        20,
    ));
    start(&handle, 20);
    let _ = transport_opened(&handle, 20);

    let mut hello_ack = peer_event(SC_SESSION_EVENT_PEER_HELLO_ACK);
    hello_ack.presence |= SC_SESSION_FIELD_AUTH_VERSION | SC_SESSION_FIELD_CHALLENGE;
    hello_ack.auth_version = 1;
    hello_ack.challenge = 80;
    let (written, effects) = apply(&handle, &hello_ack);
    assert_eq!(written, 1);
    let load = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_LOAD_CREDENTIAL,
        SC_SESSION_FIELD_OPERATION | SC_SESSION_FIELD_IDENTITY,
    );
    assert_eq!(load.operation, 22);

    let mut loaded = with_operation(SC_SESSION_EVENT_CREDENTIAL_LOADED, 22);
    loaded.credential_state = SC_SESSION_CREDENTIAL_PRESENT;
    loaded.presence |= SC_SESSION_FIELD_CREDENTIAL;
    loaded.credential = 70;
    let (written, effects) = apply(&handle, &loaded);
    assert_eq!(written, 1);
    let create = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_CREATE_AUTH_PROOF,
        SC_SESSION_FIELD_OPERATION | SC_SESSION_FIELD_CREDENTIAL | SC_SESSION_FIELD_CHALLENGE,
    );
    assert_eq!(
        (create.operation, create.credential, create.challenge),
        (23, 70, 80)
    );

    let mut created = with_operation(SC_SESSION_EVENT_AUTH_PROOF_CREATED, 23);
    created.presence |= SC_SESSION_FIELD_PROOF | SC_SESSION_FIELD_LOCAL_CHALLENGE;
    created.proof = 81;
    created.local_challenge = 82;
    let (written, effects) = apply(&handle, &created);
    assert_eq!(written, 1);
    let send_auth = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_SEND_AUTH,
        SC_SESSION_FIELD_PROOF | SC_SESSION_FIELD_CHALLENGE,
    );
    assert_eq!((send_auth.proof, send_auth.challenge), (81, 82));

    let mut peer_ack = base_event(SC_SESSION_EVENT_PEER_AUTH_ACK);
    peer_ack.presence |= SC_SESSION_FIELD_PROOF;
    peer_ack.proof = 83;
    let (written, effects) = apply(&handle, &peer_ack);
    assert_eq!(written, 1);
    let verify = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_VERIFY_MUTUAL_PROOF,
        SC_SESSION_FIELD_OPERATION
            | SC_SESSION_FIELD_CREDENTIAL
            | SC_SESSION_FIELD_CHALLENGE
            | SC_SESSION_FIELD_PROOF,
    );
    assert_eq!(
        (
            verify.operation,
            verify.credential,
            verify.challenge,
            verify.proof
        ),
        (24, 70, 82, 83)
    );

    let mut verified = with_operation(SC_SESSION_EVENT_MUTUAL_PROOF_VERIFIED, 24);
    verified.valid = 1;
    let (written, effects) = apply(&handle, &verified);
    assert_eq!(written, 1);
    let commit = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_COMMIT_CAPABILITIES,
        SC_SESSION_FIELD_OPERATION | SC_SESSION_FIELD_IDENTITY,
    );
    assert_eq!(commit.operation, 25);

    let mut committed = with_operation(SC_SESSION_EVENT_CAPABILITIES_COMMITTED, 25);
    committed.success = 1;
    let (written, effects) = apply(&handle, &committed);
    assert_eq!(written, 2);
    assert_effect(
        effects[0],
        SC_SESSION_EFFECT_CANCEL_HANDSHAKE_TIMER,
        SC_SESSION_FIELD_TIMER_TOKEN,
    );
    assert_effect(effects[1], SC_SESSION_EFFECT_NOTIFY_READY, 0);
}

#[test]
fn initiator_enrollment_persists_only_after_mutual_proof() {
    let handle = new_handle(&config(
        SC_SESSION_SIDE_INITIATOR,
        SC_SESSION_MEDIA_ROLE_HOST,
        SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED,
        30,
    ));
    start(&handle, 30);
    let _ = transport_opened(&handle, 30);

    let mut hello_ack = peer_event(SC_SESSION_EVENT_PEER_HELLO_ACK);
    hello_ack.presence |= SC_SESSION_FIELD_AUTH_VERSION
        | SC_SESSION_FIELD_CHALLENGE
        | SC_SESSION_FIELD_PEER_ENROLLMENT_KEY;
    hello_ack.auth_version = 1;
    hello_ack.challenge = 80;
    hello_ack.enrollment = 1;
    hello_ack.peer_enrollment_key = 90;
    let (_, effects) = apply(&handle, &hello_ack);
    assert_eq!(effects[0].operation, 32);

    let mut missing = with_operation(SC_SESSION_EVENT_CREDENTIAL_LOADED, 32);
    missing.credential_state = SC_SESSION_CREDENTIAL_MISSING;
    let (written, effects) = apply(&handle, &missing);
    assert_eq!(written, 1);
    let open = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_OPEN_ENROLLMENT,
        SC_SESSION_FIELD_OPERATION
            | SC_SESSION_FIELD_IDENTITY
            | SC_SESSION_FIELD_LOCAL_ENROLLMENT_KEY
            | SC_SESSION_FIELD_PEER_ENROLLMENT_KEY,
    );
    assert_eq!(
        (
            open.operation,
            open.local_enrollment_key,
            open.peer_enrollment_key
        ),
        (33, 60, 90)
    );

    let mut opened = with_operation(SC_SESSION_EVENT_ENROLLMENT_OPENED, 33);
    opened.presence |= SC_SESSION_FIELD_CANDIDATE_CREDENTIAL;
    opened.candidate_credential = 70;
    let (written, effects) = apply(&handle, &opened);
    assert_eq!(written, 1);
    let create = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_CREATE_AUTH_PROOF,
        SC_SESSION_FIELD_OPERATION | SC_SESSION_FIELD_CREDENTIAL | SC_SESSION_FIELD_CHALLENGE,
    );
    assert_eq!(
        (create.operation, create.credential, create.challenge),
        (34, 70, 80)
    );

    let mut created = with_operation(SC_SESSION_EVENT_AUTH_PROOF_CREATED, 34);
    created.presence |= SC_SESSION_FIELD_PROOF | SC_SESSION_FIELD_LOCAL_CHALLENGE;
    created.proof = 81;
    created.local_challenge = 82;
    let _ = apply(&handle, &created);
    let mut peer_ack = base_event(SC_SESSION_EVENT_PEER_AUTH_ACK);
    peer_ack.presence |= SC_SESSION_FIELD_PROOF;
    peer_ack.proof = 83;
    let (_, effects) = apply(&handle, &peer_ack);
    assert_eq!(effects[0].operation, 35);

    let mut verified = with_operation(SC_SESSION_EVENT_MUTUAL_PROOF_VERIFIED, 35);
    verified.valid = 1;
    let (written, effects) = apply(&handle, &verified);
    assert_eq!(written, 1);
    let write = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_WRITE_CREDENTIAL,
        SC_SESSION_FIELD_OPERATION | SC_SESSION_FIELD_IDENTITY | SC_SESSION_FIELD_CREDENTIAL,
    );
    assert_eq!((write.operation, write.credential), (36, 70));

    let mut completed = with_operation(SC_SESSION_EVENT_CREDENTIAL_WRITE_COMPLETED, 36);
    completed.success = 1;
    let (written, effects) = apply(&handle, &completed);
    assert_eq!(written, 1);
    let commit = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_COMMIT_CAPABILITIES,
        SC_SESSION_FIELD_OPERATION | SC_SESSION_FIELD_IDENTITY,
    );
    assert_eq!(commit.operation, 37);
}

#[test]
fn mutual_auth_responder_claims_before_emitting_final_auth_ack() {
    let handle = new_handle(&config(
        SC_SESSION_SIDE_RESPONDER,
        SC_SESSION_MEDIA_ROLE_RECEIVER,
        SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED,
        100,
    ));
    start(&handle, 100);
    let _ = transport_opened(&handle, 100);

    let mut hello = peer_event(SC_SESSION_EVENT_PEER_HELLO);
    hello.presence |= SC_SESSION_FIELD_AUTH_VERSION;
    hello.auth_version = 1;
    let (_, effects) = apply(&handle, &hello);
    assert_eq!(effects[0].operation, 102);

    let mut loaded = with_operation(SC_SESSION_EVENT_CREDENTIAL_LOADED, 102);
    loaded.credential_state = SC_SESSION_CREDENTIAL_PRESENT;
    loaded.presence |= SC_SESSION_FIELD_CREDENTIAL;
    loaded.credential = 70;
    let (written, effects) = apply(&handle, &loaded);
    assert_eq!(written, 1);
    let generate = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_GENERATE_CHALLENGE,
        SC_SESSION_FIELD_OPERATION,
    );
    assert_eq!(generate.operation, 103);

    let mut generated = with_operation(SC_SESSION_EVENT_CHALLENGE_GENERATED, 103);
    generated.presence |= SC_SESSION_FIELD_CHALLENGE;
    generated.challenge = 80;
    let (written, effects) = apply(&handle, &generated);
    assert_eq!(written, 1);
    let ack = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_SEND_HELLO_ACK,
        SC_SESSION_FIELD_GENERATION
            | SC_SESSION_FIELD_IDENTITY
            | SC_SESSION_FIELD_AUTH_VERSION
            | SC_SESSION_FIELD_CHALLENGE,
    );
    assert_eq!(ack.generation, GENERATION);
    assert_eq!(ack.auth_version, 1);
    assert_eq!(ack.challenge, 80);
    assert_eq!(u32::from(ack.media_role), SC_SESSION_MEDIA_ROLE_RECEIVER);
    assert_eq!(ack.identity, identity(LOCAL_IDENTITY));

    let mut peer_auth = base_event(SC_SESSION_EVENT_PEER_AUTH);
    peer_auth.presence |= SC_SESSION_FIELD_PROOF | SC_SESSION_FIELD_PEER_CHALLENGE;
    peer_auth.proof = 81;
    peer_auth.peer_challenge = 82;
    let (written, effects) = apply(&handle, &peer_auth);
    assert_eq!(written, 1);
    let verify = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_VERIFY_PEER_PROOF,
        SC_SESSION_FIELD_OPERATION
            | SC_SESSION_FIELD_CREDENTIAL
            | SC_SESSION_FIELD_CHALLENGE
            | SC_SESSION_FIELD_PROOF,
    );
    assert_eq!(
        (
            verify.operation,
            verify.credential,
            verify.challenge,
            verify.proof
        ),
        (104, 70, 80, 81)
    );

    let mut verified = with_operation(SC_SESSION_EVENT_PEER_PROOF_VERIFIED, 104);
    verified.valid = 1;
    let (written, effects) = apply(&handle, &verified);
    assert_eq!(written, 1);
    let claim = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_CLAIM_ADMISSION,
        SC_SESSION_FIELD_OPERATION | SC_SESSION_FIELD_IDENTITY,
    );
    assert_eq!(claim.operation, 105);

    let mut claimed = with_operation(SC_SESSION_EVENT_ADMISSION_CLAIM_SUCCEEDED, 105);
    claimed.presence |= SC_SESSION_FIELD_ADMISSION_CLAIM;
    claimed.admission_claim = 900;
    let (written, effects) = apply(&handle, &claimed);
    assert_eq!(written, 1);
    let mutual = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_CREATE_MUTUAL_PROOF,
        SC_SESSION_FIELD_OPERATION | SC_SESSION_FIELD_CREDENTIAL | SC_SESSION_FIELD_CHALLENGE,
    );
    assert_eq!(
        (mutual.operation, mutual.credential, mutual.challenge),
        (106, 70, 82)
    );

    let mut created = with_operation(SC_SESSION_EVENT_MUTUAL_PROOF_CREATED, 106);
    created.presence |= SC_SESSION_FIELD_PROOF;
    created.proof = 83;
    let (written, effects) = apply(&handle, &created);
    assert_eq!(written, 1);
    let final_ack = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_SUBMIT_FINAL_AUTH_ACK,
        SC_SESSION_FIELD_OPERATION | SC_SESSION_FIELD_PROOF,
    );
    assert_eq!((final_ack.operation, final_ack.proof), (107, 83));

    let mut submitted = with_operation(SC_SESSION_EVENT_FINAL_ACK_SUBMITTED, 107);
    submitted.success = 1;
    let (_, effects) = apply(&handle, &submitted);
    assert_eq!(
        effects[0].effect_type,
        SC_SESSION_EFFECT_COMMIT_CAPABILITIES
    );
    assert_eq!(effects[0].operation, 108);
}

#[test]
fn responder_enrollment_approves_prepares_and_persists_before_final_proof() {
    let handle = new_handle(&config(
        SC_SESSION_SIDE_RESPONDER,
        SC_SESSION_MEDIA_ROLE_RECEIVER,
        SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED,
        200,
    ));
    start(&handle, 200);
    let _ = transport_opened(&handle, 200);

    let mut hello = peer_event(SC_SESSION_EVENT_PEER_HELLO);
    hello.presence |= SC_SESSION_FIELD_AUTH_VERSION | SC_SESSION_FIELD_PEER_ENROLLMENT_KEY;
    hello.auth_version = 1;
    hello.peer_enrollment_key = 90;
    let _ = apply(&handle, &hello);

    let mut missing = with_operation(SC_SESSION_EVENT_CREDENTIAL_LOADED, 202);
    missing.credential_state = SC_SESSION_CREDENTIAL_MISSING;
    let (written, effects) = apply(&handle, &missing);
    assert_eq!(written, 1);
    let approval = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_REQUEST_ENROLLMENT_APPROVAL,
        SC_SESSION_FIELD_OPERATION
            | SC_SESSION_FIELD_IDENTITY
            | SC_SESSION_FIELD_PEER_ENROLLMENT_KEY,
    );
    assert_eq!(
        (approval.operation, approval.peer_enrollment_key),
        (203, 90)
    );

    let mut approved = with_operation(SC_SESSION_EVENT_ENROLLMENT_APPROVED, 203);
    approved.approved = 1;
    let (written, effects) = apply(&handle, &approved);
    assert_eq!(written, 1);
    let prepare = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_PREPARE_ENROLLMENT,
        SC_SESSION_FIELD_OPERATION
            | SC_SESSION_FIELD_IDENTITY
            | SC_SESSION_FIELD_LOCAL_ENROLLMENT_KEY
            | SC_SESSION_FIELD_PEER_ENROLLMENT_KEY,
    );
    assert_eq!(
        (
            prepare.operation,
            prepare.local_enrollment_key,
            prepare.peer_enrollment_key
        ),
        (204, 60, 90)
    );

    let mut prepared = with_operation(SC_SESSION_EVENT_ENROLLMENT_PREPARED, 204);
    prepared.presence |= SC_SESSION_FIELD_CANDIDATE_CREDENTIAL
        | SC_SESSION_FIELD_CHALLENGE
        | SC_SESSION_FIELD_ENVELOPE;
    prepared.candidate_credential = 70;
    prepared.challenge = 80;
    prepared.envelope = 91;
    let (written, effects) = apply(&handle, &prepared);
    assert_eq!(written, 2);
    let ack = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_SEND_HELLO_ACK,
        SC_SESSION_FIELD_GENERATION
            | SC_SESSION_FIELD_IDENTITY
            | SC_SESSION_FIELD_AUTH_VERSION
            | SC_SESSION_FIELD_CHALLENGE
            | SC_SESSION_FIELD_LOCAL_ENROLLMENT_KEY,
    );
    assert_eq!(ack.enrollment, 1);
    assert_eq!((ack.challenge, ack.local_enrollment_key), (80, 60));
    let envelope = assert_effect(
        effects[1],
        SC_SESSION_EFFECT_SEND_ENROLLMENT,
        SC_SESSION_FIELD_ENVELOPE,
    );
    assert_eq!(envelope.envelope, 91);

    let mut peer_auth = base_event(SC_SESSION_EVENT_PEER_AUTH);
    peer_auth.presence |= SC_SESSION_FIELD_PROOF | SC_SESSION_FIELD_PEER_CHALLENGE;
    peer_auth.proof = 81;
    peer_auth.peer_challenge = 82;
    let _ = apply(&handle, &peer_auth);
    let mut verified = with_operation(SC_SESSION_EVENT_PEER_PROOF_VERIFIED, 205);
    verified.valid = 1;
    let _ = apply(&handle, &verified);
    let mut claimed = with_operation(SC_SESSION_EVENT_ADMISSION_CLAIM_SUCCEEDED, 206);
    claimed.presence |= SC_SESSION_FIELD_ADMISSION_CLAIM;
    claimed.admission_claim = 900;
    let (written, effects) = apply(&handle, &claimed);
    assert_eq!(written, 1);
    let write = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_WRITE_CREDENTIAL,
        SC_SESSION_FIELD_OPERATION | SC_SESSION_FIELD_IDENTITY | SC_SESSION_FIELD_CREDENTIAL,
    );
    assert_eq!((write.operation, write.credential), (207, 70));

    let mut completed = with_operation(SC_SESSION_EVENT_CREDENTIAL_WRITE_COMPLETED, 207);
    completed.success = 1;
    let (written, effects) = apply(&handle, &completed);
    assert_eq!(written, 1);
    let mutual = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_CREATE_MUTUAL_PROOF,
        SC_SESSION_FIELD_OPERATION | SC_SESSION_FIELD_CREDENTIAL | SC_SESSION_FIELD_CHALLENGE,
    );
    assert_eq!(
        (mutual.operation, mutual.credential, mutual.challenge),
        (208, 70, 82)
    );
}

fn initiator_at_pending_credential_write(first_operation: u64) -> Handle {
    let handle = new_handle(&config(
        SC_SESSION_SIDE_INITIATOR,
        SC_SESSION_MEDIA_ROLE_HOST,
        SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED,
        first_operation,
    ));
    start(&handle, first_operation);
    let _ = transport_opened(&handle, first_operation);
    let mut hello_ack = peer_event(SC_SESSION_EVENT_PEER_HELLO_ACK);
    hello_ack.presence |= SC_SESSION_FIELD_AUTH_VERSION
        | SC_SESSION_FIELD_CHALLENGE
        | SC_SESSION_FIELD_PEER_ENROLLMENT_KEY;
    hello_ack.auth_version = 1;
    hello_ack.challenge = 80;
    hello_ack.enrollment = 1;
    hello_ack.peer_enrollment_key = 90;
    let _ = apply(&handle, &hello_ack);
    let mut missing = with_operation(SC_SESSION_EVENT_CREDENTIAL_LOADED, first_operation + 2);
    missing.credential_state = SC_SESSION_CREDENTIAL_MISSING;
    let _ = apply(&handle, &missing);
    let mut opened = with_operation(SC_SESSION_EVENT_ENROLLMENT_OPENED, first_operation + 3);
    opened.presence |= SC_SESSION_FIELD_CANDIDATE_CREDENTIAL;
    opened.candidate_credential = 70;
    let _ = apply(&handle, &opened);
    let mut created = with_operation(SC_SESSION_EVENT_AUTH_PROOF_CREATED, first_operation + 4);
    created.presence |= SC_SESSION_FIELD_PROOF | SC_SESSION_FIELD_LOCAL_CHALLENGE;
    created.proof = 81;
    created.local_challenge = 82;
    let _ = apply(&handle, &created);
    let mut peer_ack = base_event(SC_SESSION_EVENT_PEER_AUTH_ACK);
    peer_ack.presence |= SC_SESSION_FIELD_PROOF;
    peer_ack.proof = 83;
    let _ = apply(&handle, &peer_ack);
    let mut verified = with_operation(SC_SESSION_EVENT_MUTUAL_PROOF_VERIFIED, first_operation + 5);
    verified.valid = 1;
    let _ = apply(&handle, &verified);
    handle
}

#[test]
fn close_cancels_timer_and_pending_credential_write_exactly_once() {
    let handle = initiator_at_pending_credential_write(10);
    let (written, effects) = apply(&handle, &base_event(SC_SESSION_EVENT_CLOSE_REQUESTED));
    assert_eq!(written, 3);
    let timer = assert_effect(
        effects[0],
        SC_SESSION_EFFECT_CANCEL_HANDSHAKE_TIMER,
        SC_SESSION_FIELD_TIMER_TOKEN,
    );
    assert_eq!(timer.timer_token, 11);
    let write = assert_effect(
        effects[1],
        SC_SESSION_EFFECT_CANCEL_CREDENTIAL_WRITE,
        SC_SESSION_FIELD_OPERATION,
    );
    assert_eq!(write.operation, 16);
    assert_effect(effects[2], SC_SESSION_EFFECT_CLOSE_TRANSPORT, 0);

    assert_eq!(
        apply(&handle, &base_event(SC_SESSION_EVENT_CLOSE_REQUESTED)).0,
        0
    );
    let mut late_write = with_operation(SC_SESSION_EVENT_CREDENTIAL_WRITE_COMPLETED, 16);
    late_write.success = 1;
    assert_eq!(apply(&handle, &late_write).0, 0);
    let (written, effects) = apply(&handle, &base_event(SC_SESSION_EVENT_TRANSPORT_CLOSED));
    assert_eq!(written, 1);
    assert_effect(effects[0], SC_SESSION_EFFECT_NOTIFY_CLOSED, 0);
}

#[test]
fn failed_credential_write_is_terminal_and_no_longer_pending() {
    let handle = initiator_at_pending_credential_write(20);
    let mut failed = with_operation(SC_SESSION_EVENT_CREDENTIAL_WRITE_COMPLETED, 26);
    failed.success = 0;
    let (written, effects) = apply(&handle, &failed);
    assert_eq!(written, 3);
    assert_eq!(
        fatal_reason(&effects, written),
        SC_SESSION_FATAL_CREDENTIAL_UNAVAILABLE
    );
    let state = snapshot(&handle);
    assert_eq!(state.phase, SC_SESSION_PHASE_FATAL);
    assert_eq!(state.pending_operation_count, 0);
    assert_eq!(state.pending_timer_count, 0);
    assert_eq!(
        apply(&handle, &base_event(SC_SESSION_EVENT_CLOSE_REQUESTED)).0,
        0
    );
}

fn fatal_reason(effects: &[ScSessionEffectV1], written: u32) -> u32 {
    assert!(written > 0);
    let fatal = assert_effect(
        effects[written as usize - 1],
        SC_SESSION_EFFECT_NOTIFY_FATAL,
        0,
    );
    fatal.fatal_reason
}

#[test]
fn every_fatal_reason_is_typed_and_cleanup_is_bounded() {
    let auth_required = new_handle(&config(
        SC_SESSION_SIDE_RESPONDER,
        SC_SESSION_MEDIA_ROLE_RECEIVER,
        SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED,
        10,
    ));
    start(&auth_required, 10);
    let _ = transport_opened(&auth_required, 10);
    let (written, effects) = apply(&auth_required, &peer_event(SC_SESSION_EVENT_PEER_HELLO));
    assert_eq!(
        fatal_reason(&effects, written),
        SC_SESSION_FATAL_AUTHENTICATION_REQUIRED
    );

    let pairing_rejected = new_handle(&config(
        SC_SESSION_SIDE_RESPONDER,
        SC_SESSION_MEDIA_ROLE_RECEIVER,
        SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED,
        20,
    ));
    start(&pairing_rejected, 20);
    let _ = transport_opened(&pairing_rejected, 20);
    let mut hello = peer_event(SC_SESSION_EVENT_PEER_HELLO);
    hello.presence |= SC_SESSION_FIELD_AUTH_VERSION | SC_SESSION_FIELD_PEER_ENROLLMENT_KEY;
    hello.auth_version = 1;
    hello.peer_enrollment_key = 90;
    let _ = apply(&pairing_rejected, &hello);
    let mut missing = with_operation(SC_SESSION_EVENT_CREDENTIAL_LOADED, 22);
    missing.credential_state = SC_SESSION_CREDENTIAL_MISSING;
    let _ = apply(&pairing_rejected, &missing);
    let mut rejected = with_operation(SC_SESSION_EVENT_ENROLLMENT_APPROVED, 23);
    rejected.approved = 0;
    let (written, effects) = apply(&pairing_rejected, &rejected);
    assert_eq!(
        fatal_reason(&effects, written),
        SC_SESSION_FATAL_PAIRING_REJECTED
    );

    let auth_failed = new_handle(&config(
        SC_SESSION_SIDE_RESPONDER,
        SC_SESSION_MEDIA_ROLE_RECEIVER,
        SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED,
        120,
    ));
    start(&auth_failed, 120);
    let _ = transport_opened(&auth_failed, 120);
    let mut hello = peer_event(SC_SESSION_EVENT_PEER_HELLO);
    hello.presence |= SC_SESSION_FIELD_AUTH_VERSION;
    hello.auth_version = 1;
    let _ = apply(&auth_failed, &hello);
    let mut loaded = with_operation(SC_SESSION_EVENT_CREDENTIAL_LOADED, 122);
    loaded.credential_state = SC_SESSION_CREDENTIAL_PRESENT;
    loaded.presence |= SC_SESSION_FIELD_CREDENTIAL;
    loaded.credential = 70;
    let _ = apply(&auth_failed, &loaded);
    let mut generated = with_operation(SC_SESSION_EVENT_CHALLENGE_GENERATED, 123);
    generated.presence |= SC_SESSION_FIELD_CHALLENGE;
    generated.challenge = 80;
    let _ = apply(&auth_failed, &generated);
    let mut peer_auth = base_event(SC_SESSION_EVENT_PEER_AUTH);
    peer_auth.presence |= SC_SESSION_FIELD_PROOF | SC_SESSION_FIELD_PEER_CHALLENGE;
    peer_auth.proof = 81;
    peer_auth.peer_challenge = 82;
    let _ = apply(&auth_failed, &peer_auth);
    let mut invalid_proof = with_operation(SC_SESSION_EVENT_PEER_PROOF_VERIFIED, 124);
    invalid_proof.valid = 0;
    let (written, effects) = apply(&auth_failed, &invalid_proof);
    assert_eq!(
        fatal_reason(&effects, written),
        SC_SESSION_FATAL_AUTHENTICATION_FAILED
    );

    let reenrollment = new_handle(&config(
        SC_SESSION_SIDE_INITIATOR,
        SC_SESSION_MEDIA_ROLE_HOST,
        SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED,
        30,
    ));
    start(&reenrollment, 30);
    let _ = transport_opened(&reenrollment, 30);
    let mut ack = peer_event(SC_SESSION_EVENT_PEER_HELLO_ACK);
    ack.presence |= SC_SESSION_FIELD_AUTH_VERSION
        | SC_SESSION_FIELD_CHALLENGE
        | SC_SESSION_FIELD_PEER_ENROLLMENT_KEY;
    ack.auth_version = 1;
    ack.challenge = 80;
    ack.enrollment = 1;
    ack.peer_enrollment_key = 90;
    let _ = apply(&reenrollment, &ack);
    let mut present = with_operation(SC_SESSION_EVENT_CREDENTIAL_LOADED, 32);
    present.credential_state = SC_SESSION_CREDENTIAL_PRESENT;
    present.presence |= SC_SESSION_FIELD_CREDENTIAL;
    present.credential = 70;
    let (written, effects) = apply(&reenrollment, &present);
    assert_eq!(
        fatal_reason(&effects, written),
        SC_SESSION_FATAL_UNEXPECTED_REENROLLMENT
    );

    let unavailable = new_handle(&config(
        SC_SESSION_SIDE_INITIATOR,
        SC_SESSION_MEDIA_ROLE_HOST,
        SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED,
        40,
    ));
    start(&unavailable, 40);
    let _ = transport_opened(&unavailable, 40);
    let mut ack = peer_event(SC_SESSION_EVENT_PEER_HELLO_ACK);
    ack.presence |= SC_SESSION_FIELD_AUTH_VERSION | SC_SESSION_FIELD_CHALLENGE;
    ack.auth_version = 1;
    ack.challenge = 80;
    let _ = apply(&unavailable, &ack);
    let mut failed_load = with_operation(SC_SESSION_EVENT_CREDENTIAL_LOADED, 42);
    failed_load.credential_state = SC_SESSION_CREDENTIAL_UNAVAILABLE;
    let (written, effects) = apply(&unavailable, &failed_load);
    assert_eq!(
        fatal_reason(&effects, written),
        SC_SESSION_FATAL_CREDENTIAL_UNAVAILABLE
    );

    let capability = new_handle(&config(
        SC_SESSION_SIDE_INITIATOR,
        SC_SESSION_MEDIA_ROLE_HOST,
        SC_SESSION_ORIGIN_TRUSTED_LOCAL,
        50,
    ));
    start(&capability, 50);
    let _ = transport_opened(&capability, 50);
    let _ = apply(&capability, &peer_event(SC_SESSION_EVENT_PEER_HELLO_ACK));
    let mut failed_commit = with_operation(SC_SESSION_EVENT_CAPABILITIES_COMMITTED, 52);
    failed_commit.success = 0;
    let (written, effects) = apply(&capability, &failed_commit);
    assert_eq!(
        fatal_reason(&effects, written),
        SC_SESSION_FATAL_CAPABILITY_COMMIT_FAILED
    );

    let admission = new_handle(&config(
        SC_SESSION_SIDE_RESPONDER,
        SC_SESSION_MEDIA_ROLE_RECEIVER,
        SC_SESSION_ORIGIN_TRUSTED_LOCAL,
        60,
    ));
    start(&admission, 60);
    let _ = transport_opened(&admission, 60);
    let _ = apply(&admission, &peer_event(SC_SESSION_EVENT_PEER_HELLO));
    let failed_claim = with_operation(SC_SESSION_EVENT_ADMISSION_CLAIM_FAILED, 62);
    let (written, effects) = apply(&admission, &failed_claim);
    assert_eq!(
        fatal_reason(&effects, written),
        SC_SESSION_FATAL_ADMISSION_REJECTED
    );

    let timed = new_handle(&config(
        SC_SESSION_SIDE_INITIATOR,
        SC_SESSION_MEDIA_ROLE_HOST,
        SC_SESSION_ORIGIN_TRUSTED_LOCAL,
        70,
    ));
    start(&timed, 70);
    let mut timeout = base_event(SC_SESSION_EVENT_TIMER_FIRED);
    timeout.presence |= SC_SESSION_FIELD_TIMER_TOKEN;
    timeout.timer_token = 71;
    let (written, effects) = apply(&timed, &timeout);
    assert_eq!(
        fatal_reason(&effects, written),
        SC_SESSION_FATAL_HANDSHAKE_TIMED_OUT
    );

    let exhausted = new_handle(&config(
        SC_SESSION_SIDE_INITIATOR,
        SC_SESSION_MEDIA_ROLE_HOST,
        SC_SESSION_ORIGIN_TRUSTED_LOCAL,
        u64::MAX,
    ));
    let (written, effects) = apply(&exhausted, &base_event(SC_SESSION_EVENT_START));
    assert_eq!(written, 1);
    assert_eq!(
        fatal_reason(&effects, written),
        SC_SESSION_FATAL_IDENTIFIER_SPACE_EXHAUSTED
    );

    let transport = new_handle(&config(
        SC_SESSION_SIDE_INITIATOR,
        SC_SESSION_MEDIA_ROLE_HOST,
        SC_SESSION_ORIGIN_TRUSTED_LOCAL,
        80,
    ));
    start(&transport, 80);
    let (written, effects) = apply(&transport, &base_event(SC_SESSION_EVENT_TRANSPORT_FAILED));
    assert_eq!(
        fatal_reason(&effects, written),
        SC_SESSION_FATAL_TRANSPORT_FAILED
    );

    let final_ack = new_handle(&config(
        SC_SESSION_SIDE_RESPONDER,
        SC_SESSION_MEDIA_ROLE_RECEIVER,
        SC_SESSION_ORIGIN_TRUSTED_LOCAL,
        90,
    ));
    start(&final_ack, 90);
    let _ = transport_opened(&final_ack, 90);
    let _ = apply(&final_ack, &peer_event(SC_SESSION_EVENT_PEER_HELLO));
    let mut claimed = with_operation(SC_SESSION_EVENT_ADMISSION_CLAIM_SUCCEEDED, 92);
    claimed.presence |= SC_SESSION_FIELD_ADMISSION_CLAIM;
    claimed.admission_claim = 900;
    let _ = apply(&final_ack, &claimed);
    let mut failed_ack = with_operation(SC_SESSION_EVENT_FINAL_ACK_SUBMITTED, 93);
    failed_ack.success = 0;
    let (written, effects) = apply(&final_ack, &failed_ack);
    assert_eq!(
        fatal_reason(&effects, written),
        SC_SESSION_FATAL_FINAL_ACK_FAILED
    );
    assert!(effects[..written as usize]
        .iter()
        .any(|effect| effect.effect_type == SC_SESSION_EFFECT_RELEASE_ADMISSION));
}

#[test]
fn config_rejects_invalid_enums_ids_reserved_and_identity_grammar() {
    let valid = config(
        SC_SESSION_SIDE_INITIATOR,
        SC_SESSION_MEDIA_ROLE_HOST,
        SC_SESSION_ORIGIN_TRUSTED_LOCAL,
        1,
    );
    let mut invalid = Vec::new();

    for side in [0, 3] {
        let mut value = valid;
        value.side = side;
        invalid.push((value, SC_INVALID_ARGUMENT));
    }
    for role in [0, 3] {
        let mut value = valid;
        value.media_role = role;
        invalid.push((value, SC_INVALID_ARGUMENT));
    }
    for origin in [0, 3] {
        let mut value = valid;
        value.origin = origin;
        invalid.push((value, SC_INVALID_ARGUMENT));
    }
    for mutate in [
        |value: &mut ScSessionConfigV1| value.generation = 0,
        |value: &mut ScSessionConfigV1| value.first_operation_id = 0,
        |value: &mut ScSessionConfigV1| value.local_enrollment_key = 0,
        |value: &mut ScSessionConfigV1| value.reserved0 = 1,
        |value: &mut ScSessionConfigV1| value.reserved1 = 1,
        |value: &mut ScSessionConfigV1| value.reserved2 = 1,
    ] {
        let mut value = valid;
        mutate(&mut value);
        invalid.push((value, SC_INVALID_ARGUMENT));
    }

    let mut empty = valid;
    empty.local_identity = identity(b"");
    invalid.push((empty, SC_INVALID_ARGUMENT));
    let mut long = valid;
    long.local_identity.length = 129;
    invalid.push((long, SC_INVALID_ARGUMENT));
    for bytes in [
        &[0xf0, 0x28, 0x8c, 0x28][..],
        b"left|right".as_slice(),
        b"peer\0".as_slice(),
        b"peer\x7f".as_slice(),
        "peer\u{009f}".as_bytes(),
    ] {
        let mut value = valid;
        value.local_identity = identity(bytes);
        invalid.push((value, SC_INVALID_ARGUMENT));
    }
    let mut noncanonical_tail = valid;
    noncanonical_tail.local_identity.bytes[127] = 1;
    invalid.push((noncanonical_tail, SC_INVALID_ARGUMENT));
    let mut short = valid;
    short.struct_size -= 1;
    invalid.push((short, SC_INVALID_ARGUMENT));
    let mut wrong_version = valid;
    wrong_version.api_version = 99;
    invalid.push((wrong_version, SC_UNSUPPORTED_VERSION));

    for (config, expected) in invalid {
        let mut output = ptr::dangling_mut::<ScSessionV1>();
        assert_eq!(unsafe { sc_session_new_v1(&config, &mut output) }, expected);
        assert!(output.is_null());
    }

    let mut maximum = valid;
    maximum.local_identity = identity(&[b'x'; 128]);
    let handle = new_handle(&maximum);
    let state = snapshot(&handle);
    assert_eq!(state.local_identity, maximum.local_identity);
    assert_eq!(state.generation, GENERATION);
    assert_eq!(state.first_operation_id, 1);
    assert_eq!(state.local_enrollment_key, LOCAL_KEY);

    let mut extended = valid;
    extended.struct_size += 16;
    let handle = new_handle(&extended);
    assert_eq!(snapshot(&handle).phase, SC_SESSION_PHASE_IDLE);
}

#[test]
fn event_presence_identity_booleans_and_reserved_fields_are_strict() {
    let valid_start = base_event(SC_SESSION_EVENT_START);
    let mut invalid = Vec::new();
    for mutate in [
        |event: &mut ScSessionEventV1| event.generation = 0,
        |event: &mut ScSessionEventV1| event.presence = 0,
        |event: &mut ScSessionEventV1| event.presence |= 1_u64 << 63,
        |event: &mut ScSessionEventV1| event.operation = 1,
        |event: &mut ScSessionEventV1| {
            event.presence |= SC_SESSION_FIELD_OPERATION;
        },
        |event: &mut ScSessionEventV1| event.credential_state = SC_SESSION_CREDENTIAL_MISSING,
        |event: &mut ScSessionEventV1| event.success = 1,
        |event: &mut ScSessionEventV1| event.peer_identity.bytes[0] = 1,
        |event: &mut ScSessionEventV1| event.reserved0[0] = 1,
        |event: &mut ScSessionEventV1| event.reserved1 = 1,
        |event: &mut ScSessionEventV1| event.reserved2 = 1,
        |event: &mut ScSessionEventV1| event.event_type = 0,
        |event: &mut ScSessionEventV1| event.event_type = 26,
        |event: &mut ScSessionEventV1| event.struct_size -= 1,
    ] {
        let mut event = valid_start;
        mutate(&mut event);
        invalid.push((event, SC_INVALID_ARGUMENT));
    }
    let mut wrong_version = valid_start;
    wrong_version.api_version = 99;
    invalid.push((wrong_version, SC_UNSUPPORTED_VERSION));

    let mut zero_present = with_operation(SC_SESSION_EVENT_TRANSPORT_OPENED, 1);
    zero_present.operation = 0;
    invalid.push((zero_present, SC_INVALID_ARGUMENT));

    let mut bad_bool = with_operation(SC_SESSION_EVENT_CAPABILITIES_COMMITTED, 1);
    bad_bool.success = 2;
    invalid.push((bad_bool, SC_INVALID_ARGUMENT));

    let mut bad_credential = with_operation(SC_SESSION_EVENT_CREDENTIAL_LOADED, 1);
    bad_credential.credential_state = SC_SESSION_CREDENTIAL_PRESENT;
    invalid.push((bad_credential, SC_INVALID_ARGUMENT));
    let mut extra_credential = with_operation(SC_SESSION_EVENT_CREDENTIAL_LOADED, 1);
    extra_credential.credential_state = SC_SESSION_CREDENTIAL_MISSING;
    extra_credential.presence |= SC_SESSION_FIELD_CREDENTIAL;
    extra_credential.credential = 70;
    invalid.push((extra_credential, SC_INVALID_ARGUMENT));
    let mut unknown_credential = with_operation(SC_SESSION_EVENT_CREDENTIAL_LOADED, 1);
    unknown_credential.credential_state = 4;
    invalid.push((unknown_credential, SC_INVALID_ARGUMENT));

    let mut bad_identity = peer_event(SC_SESSION_EVENT_PEER_HELLO);
    bad_identity.peer_identity = identity(b"bad|peer");
    invalid.push((bad_identity, SC_INVALID_ARGUMENT));
    let mut absent_identity = peer_event(SC_SESSION_EVENT_PEER_HELLO);
    absent_identity.peer_identity = ScSessionPeerIdentityV1::default();
    invalid.push((absent_identity, SC_INVALID_ARGUMENT));
    let mut bad_tail = peer_event(SC_SESSION_EVENT_PEER_HELLO);
    bad_tail.peer_identity.bytes[127] = 1;
    invalid.push((bad_tail, SC_INVALID_ARGUMENT));
    let mut absent_auth = peer_event(SC_SESSION_EVENT_PEER_HELLO);
    absent_auth.auth_version = 1;
    invalid.push((absent_auth, SC_INVALID_ARGUMENT));
    let mut zero_optional = peer_event(SC_SESSION_EVENT_PEER_HELLO);
    zero_optional.presence |= SC_SESSION_FIELD_PEER_ENROLLMENT_KEY;
    invalid.push((zero_optional, SC_INVALID_ARGUMENT));

    for (event, expected) in invalid {
        let handle = new_handle(&config(
            SC_SESSION_SIDE_INITIATOR,
            SC_SESSION_MEDIA_ROLE_HOST,
            SC_SESSION_ORIGIN_TRUSTED_LOCAL,
            1,
        ));
        let mut effects = [ScSessionEffectV1::default(); 8];
        let mut written = u32::MAX;
        let mut needed = u32::MAX;
        assert_eq!(
            apply_raw(
                handle.raw(),
                &event,
                effects.as_mut_ptr(),
                8,
                &mut written,
                &mut needed,
            ),
            expected,
            "event: {event:?}"
        );
        assert_eq!(written, 0);
        assert_eq!(needed, 0);
        assert_eq!(snapshot(&handle).phase, SC_SESSION_PHASE_IDLE);
        start(&handle, 1);
    }
}

#[test]
fn stale_generation_out_of_order_and_extended_prefixes_do_not_corrupt_state() {
    let handle = new_handle(&config(
        SC_SESSION_SIDE_INITIATOR,
        SC_SESSION_MEDIA_ROLE_HOST,
        SC_SESSION_ORIGIN_TRUSTED_LOCAL,
        10,
    ));
    let mut stale = base_event(SC_SESSION_EVENT_START);
    stale.generation = GENERATION + 1;
    assert_eq!(apply(&handle, &stale).0, 0);
    assert_eq!(snapshot(&handle).phase, SC_SESSION_PHASE_IDLE);

    let mut extended = base_event(SC_SESSION_EVENT_START);
    extended.struct_size += 16;
    start_with_event(&handle, &extended, 10);
    let wrong_operation = with_operation(SC_SESSION_EVENT_TRANSPORT_OPENED, 99);
    assert_eq!(apply(&handle, &wrong_operation).0, 0);
    assert_eq!(snapshot(&handle).phase, SC_SESSION_PHASE_TRANSPORT);

    #[repr(C)]
    struct ExtendedSnapshot {
        prefix: ScSessionSnapshotV1,
        future: [u8; 16],
    }
    let mut output = ExtendedSnapshot {
        prefix: ScSessionSnapshotV1 {
            struct_size: size_of::<ExtendedSnapshot>() as u32,
            api_version: SC_API_VERSION_V1,
            ..ScSessionSnapshotV1::default()
        },
        future: [0xa5; 16],
    };
    assert_eq!(
        unsafe { sc_session_snapshot_v1(handle.raw(), &mut output.prefix) },
        SC_OK
    );
    assert_eq!(output.future, [0xa5; 16]);
    assert_eq!(
        output.prefix.struct_size,
        size_of::<ExtendedSnapshot>() as u32
    );
}

fn start_with_event(handle: &Handle, event: &ScSessionEventV1, first_operation: u64) {
    let (written, effects) = apply(handle, event);
    assert_eq!(written, 2);
    assert_eq!(effects[0].operation, first_operation);
    assert_eq!(effects[1].timer_token, first_operation + 1);
}

#[test]
fn null_alignment_alias_and_snapshot_version_boundaries_fail_closed() {
    let valid = config(
        SC_SESSION_SIDE_INITIATOR,
        SC_SESSION_MEDIA_ROLE_HOST,
        SC_SESSION_ORIGIN_TRUSTED_LOCAL,
        1,
    );
    let mut output = ptr::null_mut();
    assert_eq!(
        unsafe { sc_session_new_v1(ptr::null(), &mut output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_session_new_v1(&valid, ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );
    let mut config_bytes = [0_u8; size_of::<ScSessionConfigV1>() + 1];
    let misaligned_config = unsafe { config_bytes.as_mut_ptr().add(1).cast() };
    assert_eq!(
        unsafe { sc_session_new_v1(misaligned_config, &mut output) },
        SC_INVALID_ARGUMENT
    );
    let mut aliased = valid;
    let config_pointer = &mut aliased as *mut ScSessionConfigV1;
    assert_eq!(
        unsafe { sc_session_new_v1(config_pointer, config_pointer.cast()) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(unsafe { sc_session_free_v1(ptr::null_mut()) }, SC_OK);
    assert_eq!(
        unsafe { sc_session_free_v1(ptr::without_provenance_mut::<ScSessionV1>(1)) },
        SC_INVALID_ARGUMENT
    );

    let handle = new_handle(&valid);
    let event = base_event(SC_SESSION_EVENT_START);
    let mut effects = [ScSessionEffectV1::default(); 8];
    let mut written = 0;
    let mut needed = 0;
    assert_eq!(
        apply_raw(
            ptr::null_mut(),
            &event,
            effects.as_mut_ptr(),
            8,
            &mut written,
            &mut needed,
        ),
        SC_INVALID_ARGUMENT
    );

    let mut event_bytes = [0_u8; size_of::<ScSessionEventV1>() + 1];
    let misaligned_event = unsafe { event_bytes.as_mut_ptr().add(1).cast() };
    assert_eq!(
        apply_raw(
            handle.raw(),
            misaligned_event,
            effects.as_mut_ptr(),
            8,
            &mut written,
            &mut needed,
        ),
        SC_INVALID_ARGUMENT
    );
    let mut effect_bytes =
        [0_u8; size_of::<ScSessionEffectV1>() * SC_SESSION_MAX_EFFECTS_V1 as usize + 1];
    let misaligned_effects = unsafe { effect_bytes.as_mut_ptr().add(1).cast() };
    assert_eq!(
        apply_raw(
            handle.raw(),
            &event,
            misaligned_effects,
            8,
            &mut written,
            &mut needed,
        ),
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        apply_raw(
            handle.raw(),
            &event,
            effects.as_mut_ptr(),
            8,
            &mut written,
            &mut written,
        ),
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        apply_raw(
            handle.raw(),
            ptr::null(),
            effects.as_mut_ptr(),
            8,
            &mut written,
            &mut needed,
        ),
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        apply_raw(
            handle.raw(),
            &event,
            ptr::null_mut(),
            8,
            &mut written,
            &mut needed,
        ),
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        apply_raw(
            handle.raw(),
            &event,
            effects.as_mut_ptr(),
            8,
            ptr::null_mut(),
            &mut needed,
        ),
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        apply_raw(
            handle.raw(),
            &event,
            effects.as_mut_ptr(),
            8,
            &mut written,
            ptr::null_mut(),
        ),
        SC_INVALID_ARGUMENT
    );

    let event_pointer = &event as *const ScSessionEventV1;
    assert_eq!(
        apply_raw(
            handle.raw(),
            event_pointer,
            event_pointer.cast_mut().cast(),
            8,
            &mut written,
            &mut needed,
        ),
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        apply_raw(
            handle.raw(),
            event_pointer,
            effects.as_mut_ptr(),
            8,
            event_pointer.cast_mut().cast(),
            &mut needed,
        ),
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        apply_raw(
            handle.raw(),
            event_pointer,
            effects.as_mut_ptr(),
            8,
            &mut written,
            event_pointer.cast_mut().cast(),
        ),
        SC_INVALID_ARGUMENT
    );

    let mut invalid_snapshot = ScSessionSnapshotV1 {
        struct_size: size_of::<ScSessionSnapshotV1>() as u32,
        api_version: 99,
        ..ScSessionSnapshotV1::default()
    };
    assert_eq!(
        unsafe { sc_session_snapshot_v1(handle.raw(), &mut invalid_snapshot) },
        SC_UNSUPPORTED_VERSION
    );
    assert_eq!(
        unsafe { sc_session_snapshot_v1(ptr::null(), &mut invalid_snapshot) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_session_snapshot_v1(handle.raw(), ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_session_snapshot_v1(handle.raw(), handle.raw().cast()) },
        SC_INVALID_ARGUMENT
    );

    assert_eq!(snapshot(&handle).phase, SC_SESSION_PHASE_IDLE);
}
