use superconnect_core::auth_v1::MAX_PEER_ID_UTF8_BYTES;
use superconnect_core::capability::MediaRole;
use superconnect_core::session::{
    AdmissionClaimId, ArtifactId, BoundedPeerIdentity, CredentialState, OperationId,
    PeerIdentityError, ScSession, SessionConfig, SessionConfigError, SessionEffect, SessionEffects,
    SessionEvent, SessionFatalReason, SessionGeneration, SessionOrigin, SessionPhase, SessionSide,
    TimerToken, AUTH_VERSION_1, MAX_PEER_IDENTITY_BYTES, MAX_SESSION_EFFECTS,
};

const GENERATION: SessionGeneration = SessionGeneration::new(41);

fn local() -> BoundedPeerIdentity {
    BoundedPeerIdentity::new(b"local-peer").unwrap()
}

fn peer() -> BoundedPeerIdentity {
    BoundedPeerIdentity::new(b"peer-one").unwrap()
}

fn assert_identity_rejected(value: &[u8], error: PeerIdentityError) {
    assert_eq!(BoundedPeerIdentity::new(value), Err(error));
    assert_eq!(BoundedPeerIdentity::from_static(value), Err(error));
}

fn operation(value: u64) -> OperationId {
    OperationId::new(value).unwrap()
}

fn artifact(value: u64) -> ArtifactId {
    ArtifactId::new(value).unwrap()
}

fn token(value: u64) -> TimerToken {
    TimerToken::new(value).unwrap()
}

fn claim(value: u64) -> AdmissionClaimId {
    AdmissionClaimId::new(value).unwrap()
}

fn effects(batch: SessionEffects) -> Vec<SessionEffect> {
    batch.iter().copied().collect()
}

fn initiator(origin: SessionOrigin, first_operation_id: u64) -> ScSession {
    ScSession::new(
        SessionConfig::new(
            GENERATION,
            SessionSide::Initiator,
            MediaRole::Host,
            origin,
            local(),
            artifact(60),
            first_operation_id,
        )
        .unwrap(),
    )
}

fn responder(origin: SessionOrigin, first_operation_id: u64) -> ScSession {
    ScSession::new(
        SessionConfig::new(
            GENERATION,
            SessionSide::Responder,
            MediaRole::Receiver,
            origin,
            local(),
            artifact(60),
            first_operation_id,
        )
        .unwrap(),
    )
}

fn open_transport(session: &mut ScSession, operation_id: u64) {
    let _ = session.apply(SessionEvent::Start {
        generation: GENERATION,
    });
    let _ = session.apply(SessionEvent::TransportOpened {
        generation: GENERATION,
        operation: operation(operation_id),
    });
}

#[test]
fn enrollment_effects_trace_the_caller_injected_local_key() {
    let mut initiator = ScSession::new(
        SessionConfig::new(
            GENERATION,
            SessionSide::Initiator,
            MediaRole::Host,
            SessionOrigin::MutualAuthenticationRequired,
            local(),
            artifact(60),
            10,
        )
        .unwrap(),
    );
    let _ = initiator.apply(SessionEvent::Start {
        generation: GENERATION,
    });
    assert_eq!(
        effects(initiator.apply(SessionEvent::TransportOpened {
            generation: GENERATION,
            operation: operation(10),
        })),
        vec![SessionEffect::SendHello {
            generation: GENERATION,
            identity: local(),
            media_role: MediaRole::Host,
            auth_version: AUTH_VERSION_1,
            local_enrollment_key: artifact(60),
        }]
    );
    let _ = initiator.apply(SessionEvent::PeerHelloAck {
        generation: GENERATION,
        peer: peer(),
        auth_version: Some(AUTH_VERSION_1),
        challenge: Some(artifact(70)),
        enrollment: true,
        peer_enrollment_key: Some(artifact(80)),
    });
    assert_eq!(
        effects(initiator.apply(SessionEvent::CredentialLoaded {
            generation: GENERATION,
            operation: operation(12),
            credential: CredentialState::Missing,
        })),
        vec![SessionEffect::OpenEnrollment {
            operation: operation(13),
            peer: peer(),
            local_enrollment_key: artifact(60),
            peer_enrollment_key: artifact(80),
        }]
    );

    let mut responder = ScSession::new(
        SessionConfig::new(
            GENERATION,
            SessionSide::Responder,
            MediaRole::Receiver,
            SessionOrigin::MutualAuthenticationRequired,
            local(),
            artifact(61),
            100,
        )
        .unwrap(),
    );
    open_transport(&mut responder, 100);
    let _ = responder.apply(SessionEvent::PeerHello {
        generation: GENERATION,
        peer: peer(),
        auth_version: Some(AUTH_VERSION_1),
        peer_enrollment_key: Some(artifact(80)),
    });
    let _ = responder.apply(SessionEvent::CredentialLoaded {
        generation: GENERATION,
        operation: operation(102),
        credential: CredentialState::Missing,
    });
    assert_eq!(
        effects(responder.apply(SessionEvent::EnrollmentApproved {
            generation: GENERATION,
            operation: operation(103),
            approved: true,
        })),
        vec![SessionEffect::PrepareEnrollment {
            operation: operation(104),
            peer: peer(),
            local_enrollment_key: artifact(61),
            peer_enrollment_key: artifact(80),
        }]
    );
    assert_eq!(
        effects(responder.apply(SessionEvent::EnrollmentPrepared {
            generation: GENERATION,
            operation: operation(104),
            candidate_credential: artifact(71),
            challenge: artifact(70),
            envelope: artifact(81),
        })),
        vec![
            SessionEffect::SendHelloAck {
                generation: GENERATION,
                identity: local(),
                media_role: MediaRole::Receiver,
                auth_version: Some(AUTH_VERSION_1),
                challenge: Some(artifact(70)),
                enrollment: true,
                local_enrollment_key: Some(artifact(61)),
            },
            SessionEffect::SendEnrollment {
                envelope: artifact(81),
            },
        ]
    );
}

#[test]
fn enrollment_denial_is_a_portable_pairing_rejection() {
    let mut session = responder(SessionOrigin::MutualAuthenticationRequired, 100);
    open_transport(&mut session, 100);
    let _ = session.apply(SessionEvent::PeerHello {
        generation: GENERATION,
        peer: peer(),
        auth_version: Some(AUTH_VERSION_1),
        peer_enrollment_key: Some(artifact(80)),
    });
    let _ = session.apply(SessionEvent::CredentialLoaded {
        generation: GENERATION,
        operation: operation(102),
        credential: CredentialState::Missing,
    });
    assert_eq!(
        effects(session.apply(SessionEvent::EnrollmentApproved {
            generation: GENERATION,
            operation: operation(103),
            approved: false,
        })),
        vec![
            SessionEffect::CancelHandshakeTimer { token: token(101) },
            SessionEffect::CloseTransport,
            SessionEffect::NotifyFatal(SessionFatalReason::PairingRejected),
        ]
    );
    assert_eq!(session.phase(), SessionPhase::Fatal);
}

#[test]
fn responder_waits_for_final_ack_submission_before_capability_commit() {
    let mut session = responder(SessionOrigin::MutualAuthenticationRequired, 100);
    open_transport(&mut session, 100);
    let _ = session.apply(SessionEvent::PeerHello {
        generation: GENERATION,
        peer: peer(),
        auth_version: Some(AUTH_VERSION_1),
        peer_enrollment_key: None,
    });
    let _ = session.apply(SessionEvent::CredentialLoaded {
        generation: GENERATION,
        operation: operation(102),
        credential: CredentialState::Present(artifact(71)),
    });
    let _ = session.apply(SessionEvent::ChallengeGenerated {
        generation: GENERATION,
        operation: operation(103),
        challenge: artifact(70),
    });
    let _ = session.apply(SessionEvent::PeerAuth {
        generation: GENERATION,
        proof: artifact(72),
        peer_challenge: artifact(73),
    });
    let _ = session.apply(SessionEvent::PeerProofVerified {
        generation: GENERATION,
        operation: operation(104),
        valid: true,
    });
    let _ = session.apply(SessionEvent::AdmissionClaimSucceeded {
        generation: GENERATION,
        operation: operation(105),
        claim: claim(90),
    });

    assert_eq!(
        effects(session.apply(SessionEvent::MutualProofCreated {
            generation: GENERATION,
            operation: operation(106),
            proof: artifact(74),
        })),
        vec![SessionEffect::SubmitFinalAuthAck {
            operation: operation(107),
            proof: artifact(74),
        }]
    );
    assert_eq!(session.phase(), SessionPhase::FinalAck);

    assert!(effects(session.apply(SessionEvent::CapabilitiesCommitted {
        generation: GENERATION,
        operation: operation(108),
        success: true,
    }))
    .is_empty());
    assert_eq!(session.phase(), SessionPhase::FinalAck);
    assert!(effects(session.apply(SessionEvent::FinalAckSubmitted {
        generation: GENERATION,
        operation: operation(999),
        success: true,
    }))
    .is_empty());
    assert!(effects(session.apply(SessionEvent::FinalAckSubmitted {
        generation: SessionGeneration::new(42),
        operation: operation(107),
        success: true,
    }))
    .is_empty());

    assert_eq!(
        effects(session.apply(SessionEvent::FinalAckSubmitted {
            generation: GENERATION,
            operation: operation(107),
            success: true,
        })),
        vec![SessionEffect::CommitCapabilities {
            operation: operation(108),
            peer: peer(),
            media_role: MediaRole::Receiver,
        }]
    );
    assert!(effects(session.apply(SessionEvent::FinalAckSubmitted {
        generation: GENERATION,
        operation: operation(107),
        success: true,
    }))
    .is_empty());
    assert_eq!(
        effects(session.apply(SessionEvent::CapabilitiesCommitted {
            generation: GENERATION,
            operation: operation(108),
            success: true,
        })),
        vec![
            SessionEffect::CancelHandshakeTimer { token: token(101) },
            SessionEffect::NotifyReady,
        ]
    );
}

#[test]
fn failed_final_ack_submission_is_terminal_and_releases_admission() {
    let mut session = responder(SessionOrigin::TrustedLocal, 200);
    open_transport(&mut session, 200);
    let _ = session.apply(SessionEvent::PeerHello {
        generation: GENERATION,
        peer: peer(),
        auth_version: None,
        peer_enrollment_key: None,
    });
    assert_eq!(
        effects(session.apply(SessionEvent::AdmissionClaimSucceeded {
            generation: GENERATION,
            operation: operation(202),
            claim: claim(91),
        })),
        vec![SessionEffect::SubmitFinalHelloAck {
            operation: operation(203),
            generation: GENERATION,
            identity: local(),
            media_role: MediaRole::Receiver,
        }]
    );
    assert_eq!(
        effects(session.apply(SessionEvent::FinalAckSubmitted {
            generation: GENERATION,
            operation: operation(203),
            success: false,
        })),
        vec![
            SessionEffect::CancelHandshakeTimer { token: token(201) },
            SessionEffect::ReleaseAdmission { claim: claim(91) },
            SessionEffect::CloseTransport,
            SessionEffect::NotifyFatal(SessionFatalReason::FinalAckFailed),
        ]
    );
    assert_eq!(session.phase(), SessionPhase::Fatal);
}

#[test]
fn stable_initiator_authenticates_mutually_before_capability_ready() {
    let mut session = initiator(SessionOrigin::MutualAuthenticationRequired, 10);

    assert_eq!(
        effects(session.apply(SessionEvent::Start {
            generation: GENERATION,
        })),
        vec![
            SessionEffect::OpenTransport {
                operation: operation(10),
            },
            SessionEffect::ArmHandshakeTimer { token: token(11) },
        ]
    );
    assert_eq!(session.phase(), SessionPhase::Transport);

    assert_eq!(
        effects(session.apply(SessionEvent::TransportOpened {
            generation: GENERATION,
            operation: operation(10),
        })),
        vec![SessionEffect::SendHello {
            generation: GENERATION,
            identity: local(),
            media_role: MediaRole::Host,
            auth_version: AUTH_VERSION_1,
            local_enrollment_key: artifact(60),
        }]
    );
    assert_eq!(session.phase(), SessionPhase::Hello);

    assert_eq!(
        effects(session.apply(SessionEvent::PeerHelloAck {
            generation: GENERATION,
            peer: peer(),
            auth_version: Some(AUTH_VERSION_1),
            challenge: Some(artifact(70)),
            enrollment: false,
            peer_enrollment_key: None,
        })),
        vec![SessionEffect::LoadCredential {
            operation: operation(12),
            peer: peer(),
        }]
    );
    assert_eq!(session.phase(), SessionPhase::Credential);

    assert_eq!(
        effects(session.apply(SessionEvent::CredentialLoaded {
            generation: GENERATION,
            operation: operation(12),
            credential: CredentialState::Present(artifact(71)),
        })),
        vec![SessionEffect::CreateAuthProof {
            operation: operation(13),
            credential: artifact(71),
            challenge: artifact(70),
        }]
    );
    assert_eq!(session.phase(), SessionPhase::MutualAuth);

    assert_eq!(
        effects(session.apply(SessionEvent::AuthProofCreated {
            generation: GENERATION,
            operation: operation(13),
            proof: artifact(72),
            local_challenge: artifact(73),
        })),
        vec![SessionEffect::SendAuth {
            proof: artifact(72),
            challenge: artifact(73),
        }]
    );

    assert_eq!(
        effects(session.apply(SessionEvent::PeerAuthAck {
            generation: GENERATION,
            proof: artifact(74),
        })),
        vec![SessionEffect::VerifyMutualProof {
            operation: operation(14),
            credential: artifact(71),
            challenge: artifact(73),
            proof: artifact(74),
        }]
    );
    assert!(effects(session.apply(SessionEvent::PeerAuthAck {
        generation: GENERATION,
        proof: artifact(74),
    }))
    .is_empty());

    assert_eq!(
        effects(session.apply(SessionEvent::MutualProofVerified {
            generation: GENERATION,
            operation: operation(14),
            valid: true,
        })),
        vec![SessionEffect::CommitCapabilities {
            operation: operation(15),
            peer: peer(),
            media_role: MediaRole::Host,
        }]
    );
    assert_eq!(session.phase(), SessionPhase::CapabilityCommit);

    assert_eq!(
        effects(session.apply(SessionEvent::CapabilitiesCommitted {
            generation: GENERATION,
            operation: operation(15),
            success: true,
        })),
        vec![
            SessionEffect::CancelHandshakeTimer { token: token(11) },
            SessionEffect::NotifyReady,
        ]
    );
    assert_eq!(session.phase(), SessionPhase::Ready);
    assert!(effects(session.apply(SessionEvent::CapabilitiesCommitted {
        generation: GENERATION,
        operation: operation(15),
        success: true,
    }))
    .is_empty());
    assert_eq!(
        effects(session.apply(SessionEvent::StreamingStarted {
            generation: GENERATION,
        })),
        vec![SessionEffect::NotifyStreaming]
    );
    assert!(effects(session.apply(SessionEvent::StreamingStarted {
        generation: GENERATION,
    }))
    .is_empty());
    assert_eq!(session.phase(), SessionPhase::Streaming);
    assert!(session.invariants_hold());
}

#[test]
fn first_enrollment_writes_credential_only_after_mutual_proof() {
    let mut session = initiator(SessionOrigin::MutualAuthenticationRequired, 10);
    open_transport(&mut session, 10);

    assert!(matches!(
        effects(session.apply(SessionEvent::PeerHelloAck {
            generation: GENERATION,
            peer: peer(),
            auth_version: Some(AUTH_VERSION_1),
            challenge: Some(artifact(70)),
            enrollment: true,
            peer_enrollment_key: Some(artifact(80)),
        }))
        .as_slice(),
        [SessionEffect::LoadCredential { operation: op, peer: found_peer }]
            if *op == operation(12) && *found_peer == peer()
    ));

    assert_eq!(
        effects(session.apply(SessionEvent::CredentialLoaded {
            generation: GENERATION,
            operation: operation(12),
            credential: CredentialState::Missing,
        })),
        vec![SessionEffect::OpenEnrollment {
            operation: operation(13),
            peer: peer(),
            local_enrollment_key: artifact(60),
            peer_enrollment_key: artifact(80),
        }]
    );
    assert_eq!(session.phase(), SessionPhase::Enrollment);

    assert_eq!(
        effects(session.apply(SessionEvent::EnrollmentOpened {
            generation: GENERATION,
            operation: operation(13),
            candidate_credential: artifact(71),
        })),
        vec![SessionEffect::CreateAuthProof {
            operation: operation(14),
            credential: artifact(71),
            challenge: artifact(70),
        }]
    );
    let _ = session.apply(SessionEvent::AuthProofCreated {
        generation: GENERATION,
        operation: operation(14),
        proof: artifact(72),
        local_challenge: artifact(73),
    });
    let before_proof = session.apply(SessionEvent::PeerAuthAck {
        generation: GENERATION,
        proof: artifact(74),
    });
    assert!(before_proof
        .iter()
        .all(|effect| !matches!(effect, SessionEffect::WriteCredential { .. })));

    assert_eq!(
        effects(session.apply(SessionEvent::MutualProofVerified {
            generation: GENERATION,
            operation: operation(15),
            valid: true,
        })),
        vec![SessionEffect::WriteCredential {
            operation: operation(16),
            peer: peer(),
            credential: artifact(71),
        }]
    );
    assert_eq!(
        effects(session.apply(SessionEvent::CredentialWriteCompleted {
            generation: GENERATION,
            operation: operation(16),
            success: true,
        })),
        vec![SessionEffect::CommitCapabilities {
            operation: operation(17),
            peer: peer(),
            media_role: MediaRole::Host,
        }]
    );
}

#[test]
fn trusted_local_initiator_uses_only_the_driver_origin_fact() {
    let mut session = initiator(SessionOrigin::TrustedLocal, 20);
    open_transport(&mut session, 20);

    assert_eq!(
        effects(session.apply(SessionEvent::PeerHelloAck {
            generation: GENERATION,
            peer: peer(),
            auth_version: None,
            challenge: None,
            enrollment: false,
            peer_enrollment_key: None,
        })),
        vec![SessionEffect::CommitCapabilities {
            operation: operation(22),
            peer: peer(),
            media_role: MediaRole::Host,
        }]
    );
}

#[test]
fn responder_claims_admission_before_success_ack_or_ready() {
    let mut session = responder(SessionOrigin::MutualAuthenticationRequired, 100);
    open_transport(&mut session, 100);

    assert_eq!(
        effects(session.apply(SessionEvent::PeerHello {
            generation: GENERATION,
            peer: peer(),
            auth_version: Some(AUTH_VERSION_1),
            peer_enrollment_key: Some(artifact(80)),
        })),
        vec![SessionEffect::LoadCredential {
            operation: operation(102),
            peer: peer(),
        }]
    );
    assert_eq!(
        effects(session.apply(SessionEvent::CredentialLoaded {
            generation: GENERATION,
            operation: operation(102),
            credential: CredentialState::Present(artifact(71)),
        })),
        vec![SessionEffect::GenerateChallenge {
            operation: operation(103),
        }]
    );
    assert_eq!(
        effects(session.apply(SessionEvent::ChallengeGenerated {
            generation: GENERATION,
            operation: operation(103),
            challenge: artifact(70),
        })),
        vec![SessionEffect::SendHelloAck {
            generation: GENERATION,
            identity: local(),
            media_role: MediaRole::Receiver,
            auth_version: Some(AUTH_VERSION_1),
            challenge: Some(artifact(70)),
            enrollment: false,
            local_enrollment_key: None,
        }]
    );

    assert_eq!(
        effects(session.apply(SessionEvent::PeerAuth {
            generation: GENERATION,
            proof: artifact(72),
            peer_challenge: artifact(73),
        })),
        vec![SessionEffect::VerifyPeerProof {
            operation: operation(104),
            credential: artifact(71),
            challenge: artifact(70),
            proof: artifact(72),
        }]
    );
    assert_eq!(
        effects(session.apply(SessionEvent::PeerProofVerified {
            generation: GENERATION,
            operation: operation(104),
            valid: true,
        })),
        vec![SessionEffect::ClaimAdmission {
            operation: operation(105),
            peer: peer(),
        }]
    );
    assert_eq!(session.phase(), SessionPhase::Admission);

    assert_eq!(
        effects(session.apply(SessionEvent::AdmissionClaimSucceeded {
            generation: GENERATION,
            operation: operation(105),
            claim: claim(90),
        })),
        vec![SessionEffect::CreateMutualProof {
            operation: operation(106),
            credential: artifact(71),
            challenge: artifact(73),
        }]
    );
    assert_eq!(
        effects(session.apply(SessionEvent::MutualProofCreated {
            generation: GENERATION,
            operation: operation(106),
            proof: artifact(74),
        })),
        vec![SessionEffect::SubmitFinalAuthAck {
            operation: operation(107),
            proof: artifact(74),
        }]
    );
    assert!(effects(session.apply(SessionEvent::MutualProofCreated {
        generation: GENERATION,
        operation: operation(106),
        proof: artifact(74),
    }))
    .is_empty());
    assert_eq!(
        effects(session.apply(SessionEvent::FinalAckSubmitted {
            generation: GENERATION,
            operation: operation(107),
            success: true,
        })),
        vec![SessionEffect::CommitCapabilities {
            operation: operation(108),
            peer: peer(),
            media_role: MediaRole::Receiver,
        }]
    );
}

#[test]
fn trusted_local_responder_claims_before_hello_ack() {
    let mut session = responder(SessionOrigin::TrustedLocal, 200);
    open_transport(&mut session, 200);

    assert_eq!(
        effects(session.apply(SessionEvent::PeerHello {
            generation: GENERATION,
            peer: peer(),
            auth_version: None,
            peer_enrollment_key: None,
        })),
        vec![SessionEffect::ClaimAdmission {
            operation: operation(202),
            peer: peer(),
        }]
    );
    assert_eq!(
        effects(session.apply(SessionEvent::AdmissionClaimSucceeded {
            generation: GENERATION,
            operation: operation(202),
            claim: claim(91),
        })),
        vec![SessionEffect::SubmitFinalHelloAck {
            operation: operation(203),
            generation: GENERATION,
            identity: local(),
            media_role: MediaRole::Receiver,
        }]
    );
    assert_eq!(
        effects(session.apply(SessionEvent::FinalAckSubmitted {
            generation: GENERATION,
            operation: operation(203),
            success: true,
        })),
        vec![SessionEffect::CommitCapabilities {
            operation: operation(204),
            peer: peer(),
            media_role: MediaRole::Receiver,
        }]
    );
}

#[test]
fn responder_enrollment_persists_only_after_proof_and_claim_then_acks() {
    let mut session = responder(SessionOrigin::MutualAuthenticationRequired, 100);
    open_transport(&mut session, 100);
    let _ = session.apply(SessionEvent::PeerHello {
        generation: GENERATION,
        peer: peer(),
        auth_version: Some(AUTH_VERSION_1),
        peer_enrollment_key: Some(artifact(80)),
    });

    assert_eq!(
        effects(session.apply(SessionEvent::CredentialLoaded {
            generation: GENERATION,
            operation: operation(102),
            credential: CredentialState::Missing,
        })),
        vec![SessionEffect::RequestEnrollmentApproval {
            operation: operation(103),
            peer: peer(),
            peer_enrollment_key: artifact(80),
        }]
    );
    assert_eq!(
        effects(session.apply(SessionEvent::EnrollmentApproved {
            generation: GENERATION,
            operation: operation(103),
            approved: true,
        })),
        vec![SessionEffect::PrepareEnrollment {
            operation: operation(104),
            peer: peer(),
            local_enrollment_key: artifact(60),
            peer_enrollment_key: artifact(80),
        }]
    );
    assert_eq!(
        effects(session.apply(SessionEvent::EnrollmentPrepared {
            generation: GENERATION,
            operation: operation(104),
            candidate_credential: artifact(71),
            challenge: artifact(70),
            envelope: artifact(81),
        })),
        vec![
            SessionEffect::SendHelloAck {
                generation: GENERATION,
                identity: local(),
                media_role: MediaRole::Receiver,
                auth_version: Some(AUTH_VERSION_1),
                challenge: Some(artifact(70)),
                enrollment: true,
                local_enrollment_key: Some(artifact(60)),
            },
            SessionEffect::SendEnrollment {
                envelope: artifact(81),
            },
        ]
    );
    let _ = session.apply(SessionEvent::PeerAuth {
        generation: GENERATION,
        proof: artifact(72),
        peer_challenge: artifact(73),
    });
    let _ = session.apply(SessionEvent::PeerProofVerified {
        generation: GENERATION,
        operation: operation(105),
        valid: true,
    });
    assert_eq!(
        effects(session.apply(SessionEvent::AdmissionClaimSucceeded {
            generation: GENERATION,
            operation: operation(106),
            claim: claim(90),
        })),
        vec![SessionEffect::WriteCredential {
            operation: operation(107),
            peer: peer(),
            credential: artifact(71),
        }]
    );
    assert_eq!(
        effects(session.apply(SessionEvent::CredentialWriteCompleted {
            generation: GENERATION,
            operation: operation(107),
            success: true,
        })),
        vec![SessionEffect::CreateMutualProof {
            operation: operation(108),
            credential: artifact(71),
            challenge: artifact(73),
        }]
    );
    assert_eq!(
        effects(session.apply(SessionEvent::MutualProofCreated {
            generation: GENERATION,
            operation: operation(108),
            proof: artifact(74),
        })),
        vec![SessionEffect::SubmitFinalAuthAck {
            operation: operation(109),
            proof: artifact(74),
        }]
    );
    assert_eq!(
        effects(session.apply(SessionEvent::FinalAckSubmitted {
            generation: GENERATION,
            operation: operation(109),
            success: true,
        })),
        vec![SessionEffect::CommitCapabilities {
            operation: operation(110),
            peer: peer(),
            media_role: MediaRole::Receiver,
        }]
    );
}

#[test]
fn wireless_missing_auth_facts_fail_closed_before_external_work() {
    let mut responder = responder(SessionOrigin::MutualAuthenticationRequired, 30);
    open_transport(&mut responder, 30);
    assert_eq!(
        effects(responder.apply(SessionEvent::PeerHello {
            generation: GENERATION,
            peer: peer(),
            auth_version: None,
            peer_enrollment_key: Some(artifact(80)),
        })),
        vec![
            SessionEffect::CancelHandshakeTimer { token: token(31) },
            SessionEffect::CloseTransport,
            SessionEffect::NotifyFatal(SessionFatalReason::AuthenticationRequired),
        ]
    );

    let mut initiator = initiator(SessionOrigin::MutualAuthenticationRequired, 40);
    open_transport(&mut initiator, 40);
    assert_eq!(
        effects(initiator.apply(SessionEvent::PeerHelloAck {
            generation: GENERATION,
            peer: peer(),
            auth_version: Some(AUTH_VERSION_1),
            challenge: None,
            enrollment: false,
            peer_enrollment_key: None,
        })),
        vec![
            SessionEffect::CancelHandshakeTimer { token: token(41) },
            SessionEffect::CloseTransport,
            SessionEffect::NotifyFatal(SessionFatalReason::AuthenticationRequired),
        ]
    );
}

#[test]
fn known_secret_rejects_unsolicited_reenrollment_as_terminal() {
    let mut session = initiator(SessionOrigin::MutualAuthenticationRequired, 50);
    open_transport(&mut session, 50);
    let _ = session.apply(SessionEvent::PeerHelloAck {
        generation: GENERATION,
        peer: peer(),
        auth_version: Some(AUTH_VERSION_1),
        challenge: Some(artifact(70)),
        enrollment: true,
        peer_enrollment_key: Some(artifact(80)),
    });
    assert_eq!(
        effects(session.apply(SessionEvent::CredentialLoaded {
            generation: GENERATION,
            operation: operation(52),
            credential: CredentialState::Present(artifact(71)),
        })),
        vec![
            SessionEffect::CancelHandshakeTimer { token: token(51) },
            SessionEffect::CloseTransport,
            SessionEffect::NotifyFatal(SessionFatalReason::UnexpectedReenrollment),
        ]
    );
}

#[test]
fn credential_store_unavailable_never_degrades_to_first_enrollment() {
    let mut initiator = initiator(SessionOrigin::MutualAuthenticationRequired, 60);
    open_transport(&mut initiator, 60);
    let _ = initiator.apply(SessionEvent::PeerHelloAck {
        generation: GENERATION,
        peer: peer(),
        auth_version: Some(AUTH_VERSION_1),
        challenge: Some(artifact(70)),
        enrollment: true,
        peer_enrollment_key: Some(artifact(80)),
    });
    assert_eq!(
        effects(initiator.apply(SessionEvent::CredentialLoaded {
            generation: GENERATION,
            operation: operation(62),
            credential: CredentialState::Unavailable,
        })),
        vec![
            SessionEffect::CancelHandshakeTimer { token: token(61) },
            SessionEffect::CloseTransport,
            SessionEffect::NotifyFatal(SessionFatalReason::CredentialUnavailable),
        ]
    );

    let mut responder = responder(SessionOrigin::MutualAuthenticationRequired, 70);
    open_transport(&mut responder, 70);
    let _ = responder.apply(SessionEvent::PeerHello {
        generation: GENERATION,
        peer: peer(),
        auth_version: Some(AUTH_VERSION_1),
        peer_enrollment_key: Some(artifact(80)),
    });
    assert_eq!(
        effects(responder.apply(SessionEvent::CredentialLoaded {
            generation: GENERATION,
            operation: operation(72),
            credential: CredentialState::Unavailable,
        })),
        vec![
            SessionEffect::CancelHandshakeTimer { token: token(71) },
            SessionEffect::CloseTransport,
            SessionEffect::NotifyFatal(SessionFatalReason::CredentialUnavailable),
        ]
    );
}

#[test]
fn closing_cancels_pending_credential_write_and_is_idempotent() {
    let mut session = initiator(SessionOrigin::MutualAuthenticationRequired, 10);
    open_transport(&mut session, 10);
    let _ = session.apply(SessionEvent::PeerHelloAck {
        generation: GENERATION,
        peer: peer(),
        auth_version: Some(AUTH_VERSION_1),
        challenge: Some(artifact(70)),
        enrollment: true,
        peer_enrollment_key: Some(artifact(80)),
    });
    let _ = session.apply(SessionEvent::CredentialLoaded {
        generation: GENERATION,
        operation: operation(12),
        credential: CredentialState::Missing,
    });
    let _ = session.apply(SessionEvent::EnrollmentOpened {
        generation: GENERATION,
        operation: operation(13),
        candidate_credential: artifact(71),
    });
    let _ = session.apply(SessionEvent::AuthProofCreated {
        generation: GENERATION,
        operation: operation(14),
        proof: artifact(72),
        local_challenge: artifact(73),
    });
    let _ = session.apply(SessionEvent::PeerAuthAck {
        generation: GENERATION,
        proof: artifact(74),
    });
    let _ = session.apply(SessionEvent::MutualProofVerified {
        generation: GENERATION,
        operation: operation(15),
        valid: true,
    });

    assert_eq!(
        effects(session.apply(SessionEvent::CloseRequested {
            generation: GENERATION,
        })),
        vec![
            SessionEffect::CancelHandshakeTimer { token: token(11) },
            SessionEffect::CancelCredentialWrite {
                operation: operation(16),
            },
            SessionEffect::CloseTransport,
        ]
    );
    assert!(effects(session.apply(SessionEvent::CloseRequested {
        generation: GENERATION,
    }))
    .is_empty());
    assert!(
        effects(session.apply(SessionEvent::CredentialWriteCompleted {
            generation: GENERATION,
            operation: operation(16),
            success: true,
        }))
        .is_empty()
    );
    assert_eq!(
        effects(session.apply(SessionEvent::TransportClosed {
            generation: GENERATION,
        })),
        vec![SessionEffect::NotifyClosed]
    );
    assert!(effects(session.apply(SessionEvent::TransportClosed {
        generation: GENERATION,
    }))
    .is_empty());
}

#[test]
fn stale_generation_and_out_of_order_events_have_no_side_effects() {
    let stale = SessionGeneration::new(42);
    let mut session = initiator(SessionOrigin::MutualAuthenticationRequired, 10);
    assert!(effects(session.apply(SessionEvent::Start { generation: stale })).is_empty());
    assert_eq!(session.phase(), SessionPhase::Idle);

    let _ = session.apply(SessionEvent::Start {
        generation: GENERATION,
    });
    assert!(effects(session.apply(SessionEvent::TransportOpened {
        generation: stale,
        operation: operation(10),
    }))
    .is_empty());
    assert!(effects(session.apply(SessionEvent::PeerAuth {
        generation: GENERATION,
        proof: artifact(72),
        peer_challenge: artifact(73),
    }))
    .is_empty());
    assert_eq!(session.phase(), SessionPhase::Transport);
}

#[test]
fn responder_admission_loser_never_sends_success_ack_or_ready() {
    let mut session = responder(SessionOrigin::MutualAuthenticationRequired, 100);
    open_transport(&mut session, 100);
    let _ = session.apply(SessionEvent::PeerHello {
        generation: GENERATION,
        peer: peer(),
        auth_version: Some(AUTH_VERSION_1),
        peer_enrollment_key: None,
    });
    let _ = session.apply(SessionEvent::CredentialLoaded {
        generation: GENERATION,
        operation: operation(102),
        credential: CredentialState::Present(artifact(71)),
    });
    let _ = session.apply(SessionEvent::ChallengeGenerated {
        generation: GENERATION,
        operation: operation(103),
        challenge: artifact(70),
    });
    let _ = session.apply(SessionEvent::PeerAuth {
        generation: GENERATION,
        proof: artifact(72),
        peer_challenge: artifact(73),
    });
    let _ = session.apply(SessionEvent::PeerProofVerified {
        generation: GENERATION,
        operation: operation(104),
        valid: true,
    });

    assert_eq!(
        effects(session.apply(SessionEvent::AdmissionClaimFailed {
            generation: GENERATION,
            operation: operation(105),
        })),
        vec![
            SessionEffect::CancelHandshakeTimer { token: token(101) },
            SessionEffect::CloseTransport,
            SessionEffect::NotifyFatal(SessionFatalReason::AdmissionRejected),
        ]
    );
}

#[test]
fn timeout_and_transport_failure_cleanup_are_terminal_once() {
    let mut unopened = initiator(SessionOrigin::TrustedLocal, 1);
    let _ = unopened.apply(SessionEvent::Start {
        generation: GENERATION,
    });
    assert_eq!(
        effects(unopened.apply(SessionEvent::TimerFired {
            generation: GENERATION,
            token: token(2),
        })),
        vec![
            SessionEffect::CancelHandshakeTimer { token: token(2) },
            SessionEffect::CloseTransport,
            SessionEffect::NotifyFatal(SessionFatalReason::HandshakeTimedOut),
        ]
    );

    let mut idle = responder(SessionOrigin::TrustedLocal, 1);
    assert!(effects(idle.apply(SessionEvent::TransportFailed {
        generation: GENERATION,
    }))
    .is_empty());

    let mut timed = initiator(SessionOrigin::TrustedLocal, 10);
    let _ = timed.apply(SessionEvent::Start {
        generation: GENERATION,
    });
    assert!(effects(timed.apply(SessionEvent::TimerFired {
        generation: GENERATION,
        token: token(99),
    }))
    .is_empty());
    let _ = timed.apply(SessionEvent::TransportOpened {
        generation: GENERATION,
        operation: operation(10),
    });
    assert_eq!(
        effects(timed.apply(SessionEvent::TimerFired {
            generation: GENERATION,
            token: token(11),
        })),
        vec![
            SessionEffect::CancelHandshakeTimer { token: token(11) },
            SessionEffect::CloseTransport,
            SessionEffect::NotifyFatal(SessionFatalReason::HandshakeTimedOut),
        ]
    );
    assert!(effects(timed.apply(SessionEvent::TimerFired {
        generation: GENERATION,
        token: token(11),
    }))
    .is_empty());

    let mut failed = responder(SessionOrigin::TrustedLocal, 20);
    open_transport(&mut failed, 20);
    assert_eq!(
        effects(failed.apply(SessionEvent::TransportFailed {
            generation: GENERATION,
        })),
        vec![
            SessionEffect::CancelHandshakeTimer { token: token(21) },
            SessionEffect::CloseTransport,
            SessionEffect::NotifyFatal(SessionFatalReason::TransportFailed),
        ]
    );
    assert!(effects(failed.apply(SessionEvent::TransportFailed {
        generation: GENERATION,
    }))
    .is_empty());
}

#[test]
fn failed_credential_write_is_not_left_pending_or_cancelled_after_completion() {
    let mut session = initiator(SessionOrigin::MutualAuthenticationRequired, 10);
    open_transport(&mut session, 10);
    let _ = session.apply(SessionEvent::PeerHelloAck {
        generation: GENERATION,
        peer: peer(),
        auth_version: Some(AUTH_VERSION_1),
        challenge: Some(artifact(70)),
        enrollment: true,
        peer_enrollment_key: Some(artifact(80)),
    });
    let _ = session.apply(SessionEvent::CredentialLoaded {
        generation: GENERATION,
        operation: operation(12),
        credential: CredentialState::Missing,
    });
    let _ = session.apply(SessionEvent::EnrollmentOpened {
        generation: GENERATION,
        operation: operation(13),
        candidate_credential: artifact(71),
    });
    let _ = session.apply(SessionEvent::AuthProofCreated {
        generation: GENERATION,
        operation: operation(14),
        proof: artifact(72),
        local_challenge: artifact(73),
    });
    let _ = session.apply(SessionEvent::PeerAuthAck {
        generation: GENERATION,
        proof: artifact(74),
    });
    let _ = session.apply(SessionEvent::MutualProofVerified {
        generation: GENERATION,
        operation: operation(15),
        valid: true,
    });

    assert_eq!(
        effects(session.apply(SessionEvent::CredentialWriteCompleted {
            generation: GENERATION,
            operation: operation(16),
            success: false,
        })),
        vec![
            SessionEffect::CancelHandshakeTimer { token: token(11) },
            SessionEffect::CloseTransport,
            SessionEffect::NotifyFatal(SessionFatalReason::CredentialUnavailable),
        ]
    );
    assert_eq!(session.pending_operation_count(), 0);
}

#[test]
fn session_side_and_media_role_are_orthogonal() {
    let mut receiver_initiator = ScSession::new(
        SessionConfig::new(
            GENERATION,
            SessionSide::Initiator,
            MediaRole::Receiver,
            SessionOrigin::TrustedLocal,
            local(),
            artifact(60),
            300,
        )
        .unwrap(),
    );
    open_transport(&mut receiver_initiator, 300);
    assert_eq!(
        effects(receiver_initiator.apply(SessionEvent::PeerHelloAck {
            generation: GENERATION,
            peer: peer(),
            auth_version: None,
            challenge: None,
            enrollment: false,
            peer_enrollment_key: None,
        })),
        vec![SessionEffect::CommitCapabilities {
            operation: operation(302),
            peer: peer(),
            media_role: MediaRole::Receiver,
        }]
    );

    let mut host_responder = ScSession::new(
        SessionConfig::new(
            GENERATION,
            SessionSide::Responder,
            MediaRole::Host,
            SessionOrigin::TrustedLocal,
            local(),
            artifact(60),
            400,
        )
        .unwrap(),
    );
    open_transport(&mut host_responder, 400);
    assert_eq!(
        effects(host_responder.apply(SessionEvent::PeerHello {
            generation: GENERATION,
            peer: peer(),
            auth_version: None,
            peer_enrollment_key: None,
        })),
        vec![SessionEffect::ClaimAdmission {
            operation: operation(402),
            peer: peer(),
        }]
    );
}

#[test]
fn configuration_identity_and_identifier_space_are_fail_closed() {
    assert_eq!(MAX_PEER_IDENTITY_BYTES, MAX_PEER_ID_UTF8_BYTES);
    assert_identity_rejected(b"", PeerIdentityError::Empty);
    assert_identity_rejected(
        &[b'x'; MAX_PEER_IDENTITY_BYTES + 1],
        PeerIdentityError::TooLong {
            requested: MAX_PEER_IDENTITY_BYTES + 1,
            maximum: MAX_PEER_IDENTITY_BYTES,
        },
    );
    assert_identity_rejected(&[0xf0, 0x28, 0x8c, 0x28], PeerIdentityError::InvalidUtf8);
    assert_identity_rejected(b"left|right", PeerIdentityError::ContainsDelimiter);
    for invalid in [
        b"peer\0".as_slice(),
        b"peer\x1f".as_slice(),
        b"peer\x7f".as_slice(),
        "peer\u{009f}".as_bytes(),
    ] {
        assert_identity_rejected(invalid, PeerIdentityError::ContainsControl);
    }

    let maximum = [b'x'; MAX_PEER_IDENTITY_BYTES];
    assert_eq!(
        BoundedPeerIdentity::new(&maximum).unwrap().as_bytes(),
        maximum.as_slice()
    );
    assert_eq!(
        BoundedPeerIdentity::from_static(&maximum)
            .unwrap()
            .as_bytes(),
        maximum.as_slice()
    );
    assert_eq!(
        BoundedPeerIdentity::new("界".repeat(42).as_bytes())
            .unwrap()
            .as_bytes(),
        "界".repeat(42).as_bytes()
    );
    assert_eq!(
        SessionConfig::new(
            SessionGeneration::INVALID,
            SessionSide::Initiator,
            MediaRole::Host,
            SessionOrigin::TrustedLocal,
            local(),
            artifact(60),
            1,
        ),
        Err(SessionConfigError::InvalidGeneration)
    );
    assert_eq!(
        SessionConfig::new(
            GENERATION,
            SessionSide::Initiator,
            MediaRole::Host,
            SessionOrigin::TrustedLocal,
            local(),
            artifact(60),
            0,
        ),
        Err(SessionConfigError::InvalidFirstOperationId)
    );

    let mut exhausted = initiator(SessionOrigin::TrustedLocal, u64::MAX);
    assert_eq!(
        effects(exhausted.apply(SessionEvent::Start {
            generation: GENERATION,
        })),
        vec![SessionEffect::NotifyFatal(
            SessionFatalReason::IdentifierSpaceExhausted
        )]
    );
    assert_eq!(exhausted.phase(), SessionPhase::Fatal);
    assert_eq!(exhausted.pending_operation_count(), 0);
    assert_eq!(exhausted.pending_timer_count(), 0);
}

#[test]
fn fifty_thousand_random_events_preserve_session_invariants() {
    let mut seed = 0x9e37_79b9_7f4a_7c15_u64;
    let mut session = initiator(SessionOrigin::MutualAuthenticationRequired, 1);
    let mut ready_count = 0;
    let mut streaming_count = 0;
    let mut close_count = 0;
    let mut fatal_count = 0;
    let mut closed_count = 0;

    for index in 0..50_000_u64 {
        seed ^= seed << 7;
        seed ^= seed >> 9;
        seed ^= seed << 8;
        let generation = if seed & 1 == 0 {
            GENERATION
        } else {
            SessionGeneration::new(42)
        };
        let op = operation((seed.rotate_left(11) | 1).max(1));
        let item = artifact((seed.rotate_left(23) | 1).max(1));
        let event = match seed % 25 {
            0 => SessionEvent::Start { generation },
            1 => SessionEvent::TransportOpened {
                generation,
                operation: op,
            },
            2 => SessionEvent::PeerHello {
                generation,
                peer: peer(),
                auth_version: if seed & 2 == 0 {
                    Some(AUTH_VERSION_1)
                } else {
                    None
                },
                peer_enrollment_key: Some(item),
            },
            3 => SessionEvent::PeerHelloAck {
                generation,
                peer: peer(),
                auth_version: Some(AUTH_VERSION_1),
                challenge: Some(item),
                enrollment: seed & 4 != 0,
                peer_enrollment_key: Some(item),
            },
            4 => SessionEvent::CredentialLoaded {
                generation,
                operation: op,
                credential: if seed & 8 == 0 {
                    CredentialState::Missing
                } else {
                    CredentialState::Present(item)
                },
            },
            5 => SessionEvent::EnrollmentOpened {
                generation,
                operation: op,
                candidate_credential: item,
            },
            6 => SessionEvent::EnrollmentApproved {
                generation,
                operation: op,
                approved: seed & 16 != 0,
            },
            7 => SessionEvent::EnrollmentPrepared {
                generation,
                operation: op,
                candidate_credential: item,
                challenge: item,
                envelope: item,
            },
            8 => SessionEvent::ChallengeGenerated {
                generation,
                operation: op,
                challenge: item,
            },
            9 => SessionEvent::AuthProofCreated {
                generation,
                operation: op,
                proof: item,
                local_challenge: item,
            },
            10 => SessionEvent::PeerAuth {
                generation,
                proof: item,
                peer_challenge: item,
            },
            11 => SessionEvent::PeerProofVerified {
                generation,
                operation: op,
                valid: seed & 32 != 0,
            },
            12 => SessionEvent::AdmissionClaimSucceeded {
                generation,
                operation: op,
                claim: claim((seed.rotate_left(3) | 1).max(1)),
            },
            13 => SessionEvent::AdmissionClaimFailed {
                generation,
                operation: op,
            },
            14 => SessionEvent::MutualProofCreated {
                generation,
                operation: op,
                proof: item,
            },
            15 => SessionEvent::PeerAuthAck {
                generation,
                proof: item,
            },
            16 => SessionEvent::MutualProofVerified {
                generation,
                operation: op,
                valid: seed & 64 != 0,
            },
            17 => SessionEvent::CredentialWriteCompleted {
                generation,
                operation: op,
                success: seed & 128 != 0,
            },
            18 => SessionEvent::CapabilitiesCommitted {
                generation,
                operation: op,
                success: seed & 256 != 0,
            },
            19 => SessionEvent::FinalAckSubmitted {
                generation,
                operation: op,
                success: seed & 512 != 0,
            },
            20 => SessionEvent::StreamingStarted { generation },
            21 => SessionEvent::CloseRequested { generation },
            22 => SessionEvent::TransportClosed { generation },
            23 => SessionEvent::TimerFired {
                generation,
                token: token((seed.rotate_left(5) | 1).max(1)),
            },
            _ => SessionEvent::TransportFailed { generation },
        };
        let output = session.apply(event);
        assert!(output.len() <= MAX_SESSION_EFFECTS);
        assert!(session.pending_operation_count() <= 1);
        assert!(session.pending_timer_count() <= 1);
        assert!(
            session.invariants_hold(),
            "invariant failed after event {index}: {event:?}"
        );
        for effect in output.iter() {
            match effect {
                SessionEffect::NotifyReady => ready_count += 1,
                SessionEffect::NotifyStreaming => streaming_count += 1,
                SessionEffect::CloseTransport => close_count += 1,
                SessionEffect::NotifyFatal(_) => fatal_count += 1,
                SessionEffect::NotifyClosed => closed_count += 1,
                _ => {}
            }
        }
        assert!(ready_count <= 1);
        assert!(streaming_count <= 1);
        assert!(close_count <= 1);
        assert!(fatal_count <= 1);
        assert!(closed_count <= 1);

        if matches!(session.phase(), SessionPhase::Closed | SessionPhase::Fatal) && index % 97 == 0
        {
            session = if seed & 512 == 0 {
                initiator(SessionOrigin::MutualAuthenticationRequired, 1)
            } else {
                responder(SessionOrigin::TrustedLocal, 1)
            };
            ready_count = 0;
            streaming_count = 0;
            close_count = 0;
            fatal_count = 0;
            closed_count = 0;
        }
    }
}
