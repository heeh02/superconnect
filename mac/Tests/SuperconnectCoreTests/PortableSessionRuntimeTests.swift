import XCTest
@testable import SuperconnectCore
#if SC_RUST_SESSION_TESTS
import SuperconnectCoreFFI
#endif

final class PortableSessionRuntimeTests: XCTestCase {
    private static let local = try! PortableSessionIdentity("mac-peer")
    private static let peer = try! PortableSessionIdentity("pad-peer")

    private func generation(_ value: UInt64) -> PortableSessionGeneration {
        PortableSessionGeneration(rawValue: value)!
    }

    private func operation(_ value: UInt64) -> PortableSessionOperationID {
        PortableSessionOperationID(rawValue: value)!
    }

    private func artifact(_ value: UInt64) -> PortableSessionArtifactID {
        PortableSessionArtifactID(rawValue: value)!
    }

    private func timer(_ value: UInt64) -> PortableSessionTimerToken {
        PortableSessionTimerToken(rawValue: value)!
    }

    private func claim(_ value: UInt64) -> PortableSessionAdmissionClaimID {
        PortableSessionAdmissionClaimID(rawValue: value)!
    }

    private func configuration(
        side: PortableSessionSide = .initiator,
        mediaRole: PortableSessionMediaRole = .host,
        origin: PortableSessionOrigin = .trustedLocal,
        firstOperationID: UInt64 = 100
    ) -> PortableSessionConfiguration {
        PortableSessionConfiguration(
            generation: generation(41),
            firstOperationID: operation(firstOperationID),
            localEnrollmentKey: artifact(60),
            side: side,
            mediaRole: mediaRole,
            origin: origin,
            localIdentity: Self.local
        )
    }

    func testPublicConfigurationAndIdentityFailClosedWithoutCore() throws {
        XCTAssertNil(PortableSessionGeneration(rawValue: 0))
        XCTAssertNil(PortableSessionOperationID(rawValue: 0))
        XCTAssertNil(PortableSessionArtifactID(rawValue: 0))
        XCTAssertNil(PortableSessionTimerToken(rawValue: 0))
        XCTAssertNil(PortableSessionAdmissionClaimID(rawValue: 0))
        XCTAssertThrowsError(try PortableSessionIdentity(""))
        XCTAssertThrowsError(try PortableSessionIdentity("left|right"))
        XCTAssertThrowsError(try PortableSessionIdentity("line\nfeed"))
        XCTAssertThrowsError(try PortableSessionIdentity(String(repeating: "x", count: 129)))

        let config = configuration(side: .responder, mediaRole: .receiver)
        XCTAssertEqual(config.localIdentity, Self.local)
        XCTAssertEqual(config.side, .responder)
        XCTAssertEqual(config.mediaRole, .receiver)
        #if SC_RUST_SESSION_TESTS
        XCTAssertTrue(PortableSessionRuntime.usesPortableCore)
        XCTAssertTrue(PortableSessionRuntime.hasActiveABI)
        XCTAssertNoThrow(try PortableSessionRuntime(configuration: config))
        #else
        XCTAssertFalse(PortableSessionRuntime.usesPortableCore)
        XCTAssertFalse(PortableSessionRuntime.hasActiveABI)
        XCTAssertThrowsError(try PortableSessionRuntime(configuration: config)) { error in
            XCTAssertEqual(error as? PortableSessionError, .coreUnavailable)
        }
        #endif
    }

    func testTrustedResponderClaimsBeforeFinalAckAndNotifiesReadyOnce() throws {
        try requirePortableCore()
        let runtime = try PortableSessionRuntime(configuration: configuration(side: .responder))

        XCTAssertEqual(try runtime.apply(.start).map(\.kind), [
            .openTransport, .armHandshakeTimer,
        ])
        XCTAssertEqual(try runtime.apply(.transportOpened(operation: operation(100))), [])

        let claimEffects = try runtime.apply(.peerHello(
            peer: Self.peer,
            authVersion: nil,
            peerEnrollmentKey: nil
        ))
        XCTAssertEqual(claimEffects.map(\.kind), [.claimAdmission])
        XCTAssertEqual(claimEffects.first?.operation, operation(102))

        let ackEffects = try runtime.apply(.admissionClaimSucceeded(
            operation: operation(102),
            claim: claim(900)
        ))
        XCTAssertEqual(ackEffects.map(\.kind), [.submitFinalHelloAck])
        XCTAssertEqual(ackEffects.first?.operation, operation(103))
        XCTAssertEqual(ackEffects.first?.generation, generation(41))
        XCTAssertEqual(ackEffects.first?.identity, Self.local)

        XCTAssertEqual(try runtime.apply(.finalAckSubmitted(
            operation: operation(103), success: true
        )).map(\.kind), [.commitCapabilities])
        let ready = try runtime.apply(.capabilitiesCommitted(
            operation: operation(104), success: true
        ))
        XCTAssertEqual(ready.map(\.kind), [.cancelHandshakeTimer, .notifyReady])
        XCTAssertEqual(try runtime.apply(.capabilitiesCommitted(
            operation: operation(104), success: true
        )), [])
        XCTAssertEqual(try runtime.snapshot().phase, .ready)

        XCTAssertEqual(try runtime.apply(.streamingStarted).map(\.kind), [.notifyStreaming])
        XCTAssertEqual(try runtime.apply(.closeRequested).map(\.kind), [
            .releaseAdmission, .closeTransport,
        ])
        XCTAssertEqual(try runtime.apply(.transportClosed).map(\.kind), [.notifyClosed])
        XCTAssertEqual(try runtime.apply(.transportClosed), [])
        XCTAssertEqual(try runtime.snapshot().phase, .closed)
    }

    func testMutualAuthEnrollmentResponderClaimsBeforeFinalAuthAck() throws {
        try requirePortableCore()
        let runtime = try PortableSessionRuntime(configuration: configuration(
            side: .responder,
            mediaRole: .receiver,
            origin: .mutualAuthenticationRequired,
            firstOperationID: 200
        ))
        _ = try runtime.apply(.start)
        _ = try runtime.apply(.transportOpened(operation: operation(200)))

        let load = try runtime.apply(.peerHello(
            peer: Self.peer,
            authVersion: 1,
            peerEnrollmentKey: artifact(90)
        ))
        XCTAssertEqual(load.map(\.kind), [.loadCredential])
        XCTAssertEqual(load.first?.operation, operation(202))

        let approval = try runtime.apply(.credentialLoaded(
            operation: operation(202), state: .missing
        ))
        XCTAssertEqual(approval.map(\.kind), [.requestEnrollmentApproval])
        XCTAssertEqual(approval.first?.operation, operation(203))

        let prepare = try runtime.apply(.enrollmentApproved(
            operation: operation(203), approved: true
        ))
        XCTAssertEqual(prepare.map(\.kind), [.prepareEnrollment])
        XCTAssertEqual(prepare.first?.operation, operation(204))

        let hello = try runtime.apply(.enrollmentPrepared(
            operation: operation(204),
            candidateCredential: artifact(70),
            challenge: artifact(80),
            envelope: artifact(91)
        ))
        XCTAssertEqual(hello.map(\.kind), [.sendHelloAck, .sendEnrollment])
        XCTAssertTrue(hello[0].enrollment)
        XCTAssertEqual(hello[0].localEnrollmentKey, artifact(60))
        XCTAssertEqual(hello[1].envelope, artifact(91))

        let verify = try runtime.apply(.peerAuth(
            proof: artifact(81), peerChallenge: artifact(82)
        ))
        XCTAssertEqual(verify.map(\.kind), [.verifyPeerProof])
        XCTAssertEqual(verify.first?.operation, operation(205))

        let admission = try runtime.apply(.peerProofVerified(
            operation: operation(205), valid: true
        ))
        XCTAssertEqual(admission.map(\.kind), [.claimAdmission])
        XCTAssertEqual(admission.first?.operation, operation(206))

        let write = try runtime.apply(.admissionClaimSucceeded(
            operation: operation(206), claim: claim(900)
        ))
        XCTAssertEqual(write.map(\.kind), [.writeCredential])
        XCTAssertEqual(write.first?.operation, operation(207))

        let mutual = try runtime.apply(.credentialWriteCompleted(
            operation: operation(207), success: true
        ))
        XCTAssertEqual(mutual.map(\.kind), [.createMutualProof])
        XCTAssertEqual(mutual.first?.operation, operation(208))

        let finalAck = try runtime.apply(.mutualProofCreated(
            operation: operation(208), proof: artifact(83)
        ))
        XCTAssertEqual(finalAck.map(\.kind), [.submitFinalAuthAck])
        XCTAssertEqual(finalAck.first?.operation, operation(209))

        XCTAssertEqual(try runtime.apply(.finalAckSubmitted(
            operation: operation(209), success: true
        )).map(\.kind), [.commitCapabilities])
        XCTAssertEqual(try runtime.apply(.capabilitiesCommitted(
            operation: operation(210), success: true
        )).map(\.kind), [.cancelHandshakeTimer, .notifyReady])
        XCTAssertEqual(try runtime.snapshot().phase, .ready)
    }

    func testAllV1EventsAndEffectsAreModeledAndStaleEventsDoNotAdvance() throws {
        try requirePortableCore()
        XCTAssertEqual(PortableSessionEffectKind.allCases.count, 28)
        let events: [PortableSessionEvent] = [
            .start,
            .transportOpened(operation: operation(1)),
            .peerHelloAck(peer: Self.peer, authVersion: 1, challenge: artifact(2),
                          enrollment: true, peerEnrollmentKey: artifact(3)),
            .peerHello(peer: Self.peer, authVersion: 1, peerEnrollmentKey: artifact(3)),
            .credentialLoaded(operation: operation(1), state: .present(artifact(2))),
            .enrollmentOpened(operation: operation(1), candidateCredential: artifact(2)),
            .enrollmentApproved(operation: operation(1), approved: true),
            .enrollmentPrepared(operation: operation(1), candidateCredential: artifact(2),
                                challenge: artifact(3), envelope: artifact(4)),
            .challengeGenerated(operation: operation(1), challenge: artifact(2)),
            .authProofCreated(operation: operation(1), proof: artifact(2),
                              localChallenge: artifact(3)),
            .peerAuth(proof: artifact(2), peerChallenge: artifact(3)),
            .peerProofVerified(operation: operation(1), valid: true),
            .admissionClaimSucceeded(operation: operation(1), claim: claim(2)),
            .admissionClaimFailed(operation: operation(1)),
            .mutualProofCreated(operation: operation(1), proof: artifact(2)),
            .peerAuthAck(proof: artifact(2)),
            .mutualProofVerified(operation: operation(1), valid: true),
            .credentialWriteCompleted(operation: operation(1), success: true),
            .finalAckSubmitted(operation: operation(1), success: true),
            .capabilitiesCommitted(operation: operation(1), success: true),
            .streamingStarted,
            .closeRequested,
            .transportClosed,
            .transportFailed,
            .timerFired(token: timer(1)),
        ]
        XCTAssertEqual(events.count, 25)
        #if SC_RUST_SESSION_TESTS
        XCTAssertEqual(events.map {
            PortableSessionFFICodec.encodeEvent($0, generation: generation(41)).type
        }, (1...25).map(UInt32.init))
        #endif
        XCTAssertEqual(
            PortableSessionEffectKind.allCases.map(\.rawValue),
            (1...28).map(UInt32.init)
        )
        for event in events {
            let runtime = try PortableSessionRuntime(configuration: configuration())
            XCTAssertNoThrow(try runtime.apply(event, generation: generation(42)))
            XCTAssertEqual(try runtime.snapshot().phase, .idle)
        }
    }

    func testSnapshotPreservesCompleteConfigurationAndTerminalIsIdempotent() throws {
        try requirePortableCore()
        let config = configuration(side: .responder, mediaRole: .receiver)
        let runtime = try PortableSessionRuntime(configuration: config)
        let initial = try runtime.snapshot()
        XCTAssertEqual(initial.generation, config.generation)
        XCTAssertEqual(initial.firstOperationID, config.firstOperationID)
        XCTAssertEqual(initial.localEnrollmentKey, config.localEnrollmentKey)
        XCTAssertEqual(initial.side, config.side)
        XCTAssertEqual(initial.mediaRole, config.mediaRole)
        XCTAssertEqual(initial.origin, config.origin)
        XCTAssertEqual(initial.localIdentity, config.localIdentity)
        XCTAssertEqual(initial.pendingTimerCount, 0)
        XCTAssertEqual(initial.pendingOperationCount, 0)
        XCTAssertTrue(initial.invariantsHold)

        _ = try runtime.apply(.start)
        let token = try XCTUnwrap(
            try runtime.apply(.transportFailed).first { $0.kind == .notifyFatal }
        )
        XCTAssertEqual(token.fatalReason, .transportFailed)
        XCTAssertEqual(try runtime.apply(.transportFailed), [])
        XCTAssertEqual(try runtime.apply(.timerFired(token: timer(101))), [])
        XCTAssertEqual(try runtime.snapshot().phase, .fatal)
    }

    #if SC_RUST_SESSION_TESTS
    func testABIDecoderRejectsNoncanonicalHeadersPresenceAndSnapshot() throws {
        var effect = ScSessionEffectV1()
        effect.struct_size = UInt32(MemoryLayout<ScSessionEffectV1>.size)
        effect.api_version = UInt32(SC_API_VERSION_V1)
        effect.type = UInt32(SC_SESSION_EFFECT_NOTIFY_READY)
        XCTAssertEqual(try PortableSessionFFICodec.decodeEffect(effect).kind, .notifyReady)

        effect.struct_size -= 1
        XCTAssertThrowsError(try PortableSessionFFICodec.decodeEffect(effect))
        effect.struct_size += 1
        effect.presence = PortableSessionFFICodec.operationField
        effect.operation = 7
        XCTAssertThrowsError(try PortableSessionFFICodec.decodeEffect(effect))
        effect.presence = 0
        effect.operation = 0
        effect.identity.length = 1
        withUnsafeMutableBytes(of: &effect.identity.bytes) { $0[0] = 0x7c }
        effect.presence = PortableSessionFFICodec.identityField
        XCTAssertThrowsError(try PortableSessionFFICodec.decodeEffect(effect))

        let config = configuration()
        var snapshot = ScSessionSnapshotV1()
        snapshot.struct_size = UInt32(MemoryLayout<ScSessionSnapshotV1>.size)
        snapshot.api_version = UInt32(SC_API_VERSION_V1)
        snapshot.generation = config.generation.rawValue
        snapshot.first_operation_id = config.firstOperationID.rawValue
        snapshot.local_enrollment_key = config.localEnrollmentKey.rawValue
        snapshot.phase = PortableSessionPhase.idle.rawValue
        snapshot.side = config.side.rawValue
        snapshot.media_role = config.mediaRole.rawValue
        snapshot.origin = config.origin.rawValue
        snapshot.invariants_hold = 1
        snapshot.local_identity = PortableSessionFFICodec.encodeIdentity(config.localIdentity)
        XCTAssertNoThrow(try PortableSessionFFICodec.decodeSnapshot(
            snapshot,
            configuration: config
        ))
        snapshot.invariants_hold = 0
        XCTAssertThrowsError(try PortableSessionFFICodec.decodeSnapshot(
            snapshot,
            configuration: config
        ))
    }
    #endif

    private func requirePortableCore() throws {
        guard PortableSessionRuntime.usesPortableCore else {
            throw XCTSkip("active Rust session ABI is disabled for this package invocation")
        }
        XCTAssertTrue(PortableSessionRuntime.hasActiveABI)
    }
}
