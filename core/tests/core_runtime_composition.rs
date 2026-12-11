#![cfg(feature = "connection-recovery")]

use superconnect_core::admission::{AdmissionEffect, AdmissionEvent, OwnerId, ScAdmission};
use superconnect_core::capability::{
    CapabilitySet, MediaRole, NegotiationConfig, NegotiationEffect, NegotiationEvent,
    NegotiationSide, ProjectionIntent, ScCapabilityNegotiation, TransportKind,
};
use superconnect_core::connection_recovery::{
    ConnectionEffect, ConnectionEvent, ConnectionRecoveryConfig, DialAttemptId,
    DiscoveryGeneration, EndpointId, PathGeneration, PathState, ScConnectionRecovery,
    SessionGeneration,
};
use superconnect_core::media_ledger::{
    AuTerminal, AuToken, EncodedAuFact, GenerationChange, MediaLedgerConfig, MediaLedgerEvent,
    MediaLedgerOutcome, ScMediaLedger, SourceFrameId, StreamGeneration,
};
use superconnect_core::media_recovery::{
    AnchorBarrier, MediaRecoveryConfig, MediaRecoveryEffect, MediaRecoveryEvent,
    MediaRecoveryState, ScMediaRecovery,
};
use superconnect_core::session::{
    AdmissionClaimId, ArtifactId, BoundedPeerIdentity, OperationId, ScSession, SessionConfig,
    SessionEffect, SessionEvent, SessionOrigin, SessionPhase, SessionSide,
};
use superconnect_core::{
    DriverOperationId, InputOwnershipConfig, InputOwnershipEffect, InputOwnershipEvent,
    InputOwnershipState, RemoteResetId, ResetSendOutcome, ScInputOwnership,
};

fn owner(value: u64) -> OwnerId {
    OwnerId::new(value)
}

fn operation(value: u64) -> OperationId {
    OperationId::new(value).expect("operation fixture is nonzero")
}

fn artifact(value: u64) -> ArtifactId {
    ArtifactId::new(value).expect("artifact fixture is nonzero")
}

fn claim(value: u64) -> AdmissionClaimId {
    AdmissionClaimId::new(value).expect("claim fixture is nonzero")
}

fn identity(value: &'static [u8]) -> BoundedPeerIdentity {
    BoundedPeerIdentity::from_static(value).expect("identity fixture is canonical")
}

fn session_effects(batch: superconnect_core::session::SessionEffects) -> Vec<SessionEffect> {
    batch.iter().copied().collect()
}

fn capability_effects(
    batch: superconnect_core::capability::NegotiationEffects,
) -> Vec<NegotiationEffect> {
    batch.iter().copied().collect()
}

fn recovery_effects(
    batch: superconnect_core::media_recovery::MediaRecoveryEffects,
) -> Vec<MediaRecoveryEffect> {
    batch.iter().copied().collect()
}

fn input_effects(batch: superconnect_core::InputOwnershipEffects) -> Vec<InputOwnershipEffect> {
    batch.iter().copied().collect()
}

fn authorized(role: MediaRole) -> CapabilitySet {
    CapabilitySet::EMPTY
        .with_role(role)
        .with_projection(ProjectionIntent::Extend)
        .with_transport(TransportKind::Tcp)
}

struct TrustedResponderDriver {
    generation: SessionGeneration,
    owner: OwnerId,
    admission: ScAdmission,
    session: ScSession,
    capability: ScCapabilityNegotiation,
}

impl TrustedResponderDriver {
    fn new() -> Self {
        let generation = SessionGeneration::new(41);
        Self {
            generation,
            owner: owner(7),
            admission: ScAdmission::new(2).unwrap(),
            session: ScSession::new(
                SessionConfig::new(
                    generation,
                    SessionSide::Responder,
                    MediaRole::Receiver,
                    SessionOrigin::TrustedLocal,
                    identity(b"local-peer"),
                    artifact(60),
                    200,
                )
                .unwrap(),
            ),
            capability: ScCapabilityNegotiation::new(
                NegotiationConfig::new(
                    generation,
                    NegotiationSide::Selector,
                    MediaRole::Receiver,
                    MediaRole::Host,
                    ProjectionIntent::Extend,
                    authorized(MediaRole::Receiver),
                )
                .unwrap(),
            ),
        }
    }

    fn open_transport(&mut self) {
        let accepted = self
            .admission
            .apply(AdmissionEvent::Accepted { owner: self.owner });
        assert!(matches!(
            accepted.as_slice(),
            [AdmissionEffect::ArmTimer { .. }]
        ));
        let start = session_effects(self.session.apply(SessionEvent::Start {
            generation: self.generation,
        }));
        assert!(start.contains(&SessionEffect::OpenTransport {
            operation: operation(200),
        }));
        let _ = self.session.apply(SessionEvent::TransportOpened {
            generation: self.generation,
            operation: operation(200),
        });
    }

    fn claim_admission(&mut self, operation_id: OperationId) -> Vec<SessionEffect> {
        let admission = self
            .admission
            .apply(AdmissionEvent::Authenticated { owner: self.owner });
        assert!(admission.contains(&AdmissionEffect::Claim { owner: self.owner }));
        session_effects(self.session.apply(SessionEvent::AdmissionClaimSucceeded {
            generation: self.generation,
            operation: operation_id,
            claim: claim(self.owner.get()),
        }))
    }
}

#[test]
fn responder_claims_then_submits_final_ack_before_capability_ready() {
    let mut driver = TrustedResponderDriver::new();
    driver.open_transport();

    let hello = session_effects(driver.session.apply(SessionEvent::PeerHello {
        generation: driver.generation,
        peer: identity(b"peer-one"),
        auth_version: None,
        peer_enrollment_key: None,
    }));
    let claim_operation = match hello.as_slice() {
        [SessionEffect::ClaimAdmission { operation, .. }] => *operation,
        other => panic!("expected typed admission claim, got {other:?}"),
    };
    let claimed = driver.claim_admission(claim_operation);
    assert_eq!(
        claimed,
        vec![SessionEffect::SubmitFinalHelloAck {
            operation: operation(203),
            generation: driver.generation,
            identity: identity(b"local-peer"),
            media_role: MediaRole::Receiver,
        }]
    );
    assert_eq!(driver.session.phase(), SessionPhase::FinalAck);
    assert!(
        session_effects(driver.session.apply(SessionEvent::CapabilitiesCommitted {
            generation: driver.generation,
            operation: operation(204),
            success: true,
        }))
        .is_empty()
    );

    let final_ack = session_effects(driver.session.apply(SessionEvent::FinalAckSubmitted {
        generation: driver.generation,
        operation: operation(203),
        success: true,
    }));
    assert_eq!(
        final_ack,
        vec![SessionEffect::CommitCapabilities {
            operation: operation(204),
            peer: identity(b"peer-one"),
            media_role: MediaRole::Receiver,
        }]
    );
    let capability = capability_effects(driver.capability.apply(NegotiationEvent::PeerHello {
        generation: driver.generation,
        negotiation_version: None,
    }));
    assert!(matches!(
        capability.as_slice(),
        [
            NegotiationEffect::Committed(_),
            NegotiationEffect::Connected(_)
        ]
    ));
    let ready = session_effects(driver.session.apply(SessionEvent::CapabilitiesCommitted {
        generation: driver.generation,
        operation: operation(204),
        success: true,
    }));
    assert!(ready.contains(&SessionEffect::NotifyReady));
    assert_eq!(driver.session.phase(), SessionPhase::Ready);
    assert_eq!(driver.admission.active_owner(), Some(driver.owner));
}

struct ActiveRuntimeDriver {
    admission: ScAdmission,
    ledger: ScMediaLedger,
    recovery: ScMediaRecovery,
    stream: StreamGeneration,
}

impl ActiveRuntimeDriver {
    fn new() -> Self {
        let stream = StreamGeneration::new(10);
        Self {
            admission: ScAdmission::new(4).unwrap(),
            ledger: ScMediaLedger::new(MediaLedgerConfig::new(4).unwrap(), stream).unwrap(),
            recovery: ScMediaRecovery::new(MediaRecoveryConfig::default(), stream).unwrap(),
            stream,
        }
    }

    fn apply_admission(&mut self, event: AdmissionEvent) -> Vec<AdmissionEffect> {
        let effects = self.admission.apply(event);
        if effects
            .iter()
            .any(|effect| matches!(effect, AdmissionEffect::ActiveReleased { .. }))
        {
            let next = StreamGeneration::new(self.stream.get() + 1);
            self.ledger
                .apply(MediaLedgerEvent::GenerationChanged {
                    generation: next,
                    cause: GenerationChange::SessionReset,
                })
                .unwrap();
            let _ = self
                .recovery
                .apply(MediaRecoveryEvent::StreamGenerationChanged { generation: next });
            self.stream = next;
        }
        effects
    }
}

#[test]
fn pending_timeout_and_rejection_never_teardown_active_media_generation() {
    let mut driver = ActiveRuntimeDriver::new();
    for id in [1, 2, 3] {
        assert!(matches!(
            driver
                .apply_admission(AdmissionEvent::Accepted { owner: owner(id) })
                .as_slice(),
            [AdmissionEffect::ArmTimer { .. }]
        ));
    }
    let _ = driver.apply_admission(AdmissionEvent::Authenticated { owner: owner(1) });
    let pending_token = driver.admission.timer_token(owner(2)).unwrap();
    assert_eq!(
        driver.apply_admission(AdmissionEvent::TimedOut {
            owner: owner(2),
            token: pending_token,
        }),
        vec![
            AdmissionEffect::Close { owner: owner(2) },
            AdmissionEffect::PendingReleased { owner: owner(2) },
        ]
    );
    let rejected = driver.apply_admission(AdmissionEvent::Closed { owner: owner(3) });
    assert!(matches!(
        rejected.as_slice(),
        [
            AdmissionEffect::CancelTimer { owner: cancelled, .. },
            AdmissionEffect::PendingReleased { owner: released }
        ] if *cancelled == owner(3) && *released == owner(3)
    ));
    assert_eq!(
        driver.apply_admission(AdmissionEvent::Accepted { owner: owner(4) }),
        vec![AdmissionEffect::RejectBusy { owner: owner(4) }]
    );
    assert_eq!(driver.admission.active_owner(), Some(owner(1)));
    assert_eq!(driver.stream, StreamGeneration::new(10));
    assert_eq!(
        driver.ledger.snapshot().stream_generation,
        StreamGeneration::new(10)
    );
    assert_eq!(
        driver.recovery.snapshot().generation,
        StreamGeneration::new(10)
    );
}

fn discovery(effects: &[ConnectionEffect]) -> DiscoveryGeneration {
    effects
        .iter()
        .find_map(|effect| match effect {
            ConnectionEffect::RefreshDiscovery { generation } => Some(*generation),
            _ => None,
        })
        .expect("transition must request typed discovery")
}

fn dial(effects: &[ConnectionEffect]) -> DialAttemptId {
    effects
        .iter()
        .find_map(|effect| match effect {
            ConnectionEffect::Dial { attempt, .. } => Some(*attempt),
            _ => None,
        })
        .expect("fresh endpoint must produce a typed dial")
}

#[test]
fn path_change_requires_fresh_discovery_and_stale_callbacks_are_noops() {
    let mut connection =
        ScConnectionRecovery::new(ConnectionRecoveryConfig::new(&[10, 20], 1_000).unwrap());
    let initial_discovery = discovery(&connection.apply(ConnectionEvent::Start));
    let first_path = connection.apply(ConnectionEvent::PathChanged {
        generation: PathGeneration::new(1),
        state: PathState::Available {
            default_route_ready: false,
        },
    });
    let first_fresh = discovery(&first_path);
    assert!(connection
        .apply(ConnectionEvent::EndpointObserved {
            generation: initial_discovery,
            endpoint: EndpointId::new(9),
        })
        .is_empty());
    let first_attempt = dial(&connection.apply(ConnectionEvent::EndpointObserved {
        generation: first_fresh,
        endpoint: EndpointId::new(9),
    }));

    let changed = connection.apply(ConnectionEvent::PathChanged {
        generation: PathGeneration::new(2),
        state: PathState::Available {
            default_route_ready: false,
        },
    });
    assert!(changed.contains(&ConnectionEffect::CancelAttempt {
        attempt: first_attempt,
    }));
    let second_fresh = discovery(&changed);
    assert!(connection
        .apply(ConnectionEvent::DialSucceeded {
            attempt: first_attempt,
        })
        .is_empty());
    assert!(connection
        .apply(ConnectionEvent::EndpointObserved {
            generation: first_fresh,
            endpoint: EndpointId::new(9),
        })
        .is_empty());
    let second_attempt = dial(&connection.apply(ConnectionEvent::EndpointObserved {
        generation: second_fresh,
        endpoint: EndpointId::new(9),
    }));
    assert!(second_attempt > first_attempt);
    assert_eq!(connection.snapshot().attempt, Some(second_attempt));
}

fn pending_token(outcome: MediaLedgerOutcome) -> AuToken {
    match outcome {
        MediaLedgerOutcome::EncodedPending { token } => token,
        other => panic!("expected pending AU, got {other:?}"),
    }
}

#[test]
fn encoded_au_has_one_terminal_and_auxiliary_resumes_only_after_output_barrier() {
    let stream = StreamGeneration::new(20);
    let source = SourceFrameId::new(301);
    let mut ledger = ScMediaLedger::new(MediaLedgerConfig::new(2).unwrap(), stream).unwrap();
    let token = pending_token(
        ledger
            .apply(MediaLedgerEvent::Encoded(EncodedAuFact {
                stream_generation: stream,
                source_frame_id: source,
                encoded_bytes: 4_096,
                encoded_at: 700,
            }))
            .unwrap(),
    );
    let mut recovery = ScMediaRecovery::new(
        MediaRecoveryConfig::new(AnchorBarrier::ReceiverOutput, 2, 100, 200).unwrap(),
        stream,
    )
    .unwrap();
    let started =
        recovery_effects(recovery.apply(MediaRecoveryEvent::LossDetected { generation: stream }));
    let recovery_id = started
        .iter()
        .find_map(|effect| match effect {
            MediaRecoveryEffect::RequestReliableAnchor { recovery_id, .. } => Some(*recovery_id),
            _ => None,
        })
        .unwrap();
    assert!(!recovery.snapshot().auxiliary_active);
    assert!(matches!(
        recovery_effects(recovery.apply(MediaRecoveryEvent::AnchorPrepared {
            generation: stream,
            recovery_id,
            source_frame_id: source,
        }))
        .as_slice(),
        [MediaRecoveryEffect::SubmitReliableAnchor { .. }]
    ));
    assert_eq!(
        ledger
            .apply(MediaLedgerEvent::Terminal {
                generation: stream,
                token,
                terminal: AuTerminal::ReliableSubmitted,
            })
            .unwrap(),
        MediaLedgerOutcome::TerminalRecorded {
            token,
            terminal: AuTerminal::ReliableSubmitted,
        }
    );
    assert!(ledger
        .apply(MediaLedgerEvent::Terminal {
            generation: stream,
            token,
            terminal: AuTerminal::AuxiliarySubmitted,
        })
        .is_err());
    assert!(ledger.snapshot().is_conserved());
    assert_eq!(
        (
            ledger.snapshot().reliable_submitted,
            ledger.snapshot().pending
        ),
        (1, 0)
    );

    assert!(
        recovery_effects(recovery.apply(MediaRecoveryEvent::ReceiverAccepted {
            generation: stream,
            recovery_id,
            source_frame_id: source,
        }))
        .is_empty()
    );
    assert!(
        recovery_effects(recovery.apply(MediaRecoveryEvent::LocalSubmitted {
            generation: stream,
            recovery_id,
            source_frame_id: source,
        }))
        .is_empty()
    );
    assert_eq!(
        recovery.snapshot().state,
        MediaRecoveryState::AwaitingAnchorOutput
    );
    assert!(!recovery.snapshot().auxiliary_active);
    let completed = recovery_effects(recovery.apply(MediaRecoveryEvent::ReceiverOutput {
        generation: stream,
        recovery_id,
        source_frame_id: source,
    }));
    assert!(completed.iter().any(|effect| matches!(
        effect,
        MediaRecoveryEffect::ResumeAuxiliary {
            source_frame_id,
            ..
        } if *source_frame_id == source
    )));
    assert!(recovery.snapshot().auxiliary_active);
}

fn installed_driver(effects: &[InputOwnershipEffect]) -> DriverOperationId {
    effects
        .iter()
        .find_map(|effect| match effect {
            InputOwnershipEffect::InstallDriver { driver_id, .. } => Some(*driver_id),
            _ => None,
        })
        .unwrap()
}

fn emitted_reset(effects: &[InputOwnershipEffect]) -> RemoteResetId {
    effects
        .iter()
        .find_map(|effect| match effect {
            InputOwnershipEffect::SendRemoteReset { reset_id, .. } => Some(*reset_id),
            _ => None,
        })
        .unwrap()
}

#[test]
fn input_connection_loss_reset_release_returns_local_and_ignores_old_generation() {
    let generation = SessionGeneration::new(31);
    let stale = SessionGeneration::new(30);
    let mut input = ScInputOwnership::new(InputOwnershipConfig::new(10).unwrap());
    let begin = input_effects(input.apply(InputOwnershipEvent::Begin { generation }));
    let driver_id = installed_driver(&begin);
    assert_eq!(
        input_effects(input.apply(InputOwnershipEvent::DriverReady {
            generation,
            driver_id,
        })),
        vec![InputOwnershipEffect::OwnershipChanged {
            generation,
            state: InputOwnershipState::Remote,
        }]
    );
    assert!(
        input_effects(input.apply(InputOwnershipEvent::ConnectionLost { generation: stale }))
            .is_empty()
    );
    assert_eq!(input.state(), InputOwnershipState::Remote);

    let release = input_effects(input.apply(InputOwnershipEvent::ConnectionLost { generation }));
    let reset_id = emitted_reset(&release);
    assert!(release.contains(&InputOwnershipEffect::ReleaseDriver {
        generation,
        driver_id,
    }));
    assert_eq!(input.state(), InputOwnershipState::Releasing);
    assert!(
        input_effects(input.apply(InputOwnershipEvent::DriverReleased {
            generation: stale,
            driver_id,
        }))
        .is_empty()
    );
    assert!(
        input_effects(input.apply(InputOwnershipEvent::ResetSendSettled {
            generation,
            reset_id,
            outcome: ResetSendOutcome::TransportUnavailable,
        }))
        .is_empty()
    );
    assert_eq!(
        input_effects(input.apply(InputOwnershipEvent::DriverReleased {
            generation,
            driver_id,
        })),
        vec![InputOwnershipEffect::OwnershipChanged {
            generation,
            state: InputOwnershipState::Local,
        }]
    );
    assert_eq!(input.state(), InputOwnershipState::Local);
    assert_eq!(input.active_generation(), None);
    assert!(
        input_effects(input.apply(InputOwnershipEvent::ResetSendSettled {
            generation: stale,
            reset_id,
            outcome: ResetSendOutcome::Sent,
        }))
        .is_empty()
    );
}
