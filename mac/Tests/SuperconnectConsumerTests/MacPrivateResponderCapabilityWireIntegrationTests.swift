import Foundation
import XCTest
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

final class MacPrivateResponderCapabilityWireIntegrationTests: XCTestCase {
    func testSourceOfferCanPrecedeCommitAndReadiesExactlyOnceWithOfferGeneration() throws {
        try requireCore()
        let h = try Harness(projection: .mirror)
        let source = try offerer(generation: 9_001, projection: .mirror)
        let offer = try sent(source.apply(.peerHello(negotiationVersion: 1)))

        h.start()
        XCTAssertNoThrow(try h.receive(offer).get(), "offer must cache before Session commit")
        XCTAssertEqual(h.session.phase(), .hello)
        XCTAssertNoThrow(try h.receiveHello(version: 1).get())

        let selection = try XCTUnwrap(h.sentCapabilities.last)
        XCTAssertEqual(selection.kind, .selection)
        XCTAssertEqual(selection.generation.rawValue, 9_001)
        XCTAssertEqual(h.session.phase(), .capabilityCommit)

        let commit = try sent(source.apply(.message(selection)))
        XCTAssertEqual(commit.kind, .commit)
        XCTAssertNoThrow(try h.receive(commit).get())
        XCTAssertEqual(h.session.phase(), .ready)
        XCTAssertEqual(h.observer.ready, 1)
        XCTAssertEqual(h.sentCapabilities, [selection])

        let late = h.receive(commit)
        guard case .failure(let failure) = late else {
            return XCTFail("post-ready capability re-entered the Session path")
        }
        XCTAssertEqual(failure.reason, .postReadyControl)
        XCTAssertEqual(h.session.phase(), .ready)
        XCTAssertEqual(h.observer.ready, 1)
    }

    func testLegacyExtendReadiesButMirrorAndPrimaryFailClosed() throws {
        try requireCore()
        let legacy = try Harness(projection: .extend)
        legacy.start()
        XCTAssertNoThrow(try legacy.receiveHello(version: nil).get())
        XCTAssertEqual(legacy.session.phase(), .ready)
        XCTAssertEqual(legacy.observer.ready, 1)
        XCTAssertTrue(legacy.sentCapabilities.isEmpty)

        for projection in [PortableCapabilityProjection.mirror, .primary] {
            let candidate = try Harness(projection: projection)
            candidate.start()
            XCTAssertNoThrow(try candidate.receiveHello(version: nil).get())
            XCTAssertEqual(candidate.observer.ready, 0, "legacy silently unlocked \(projection)")
            XCTAssertEqual(candidate.session.phase(), .fatal)
            XCTAssertEqual(candidate.observer.fatals.count, 1)
            XCTAssertTrue(candidate.sentCapabilities.isEmpty)
        }
    }

    func testStaleOwnerCannotSendSelectionOrReachReady() throws {
        try requireCore()
        let h = try Harness(projection: .extend)
        h.start()
        XCTAssertNoThrow(try h.receiveHello(version: 1).get())
        XCTAssertEqual(h.session.phase(), .capabilityCommit)
        let before = h.ownerTransport.sent.count
        h.ownerTransport.inspection = .staleWireGeneration

        let source = try offerer(generation: 77, projection: .extend)
        let offer = try sent(source.apply(.peerHello(negotiationVersion: 1)))
        XCTAssertNoThrow(try h.receive(offer).get())

        XCTAssertEqual(h.ownerTransport.sent.count, before)
        XCTAssertTrue(h.sentCapabilities.isEmpty)
        XCTAssertEqual(h.observer.ready, 0)
        XCTAssertEqual(h.session.phase(), .fatal)
    }

    func testIntentV2Generation91ReadiesAfterProfileOfferSelectionCommit() throws {
        try requireCore()
        let h = try Harness(projection: .mirror)
        let profile = sourceIntentProfile(generation: 91, projection: .mirror)
        let offer = intentTransaction(kind: .offer, generation: 91, projection: .mirror)

        h.start()
        XCTAssertNoThrow(try h.receiveHello(version: 1, intentVersion: 2).get())
        XCTAssertEqual(h.session.phase(), .capabilityCommit)
        XCTAssertNoThrow(try h.receiveIntentProfile(profile).get())
        XCTAssertNoThrow(try h.receiveIntent(offer).get())

        let selection = try XCTUnwrap(h.sentIntentTransactions.last)
        XCTAssertEqual(selection.kind, .selection)
        XCTAssertEqual(selection.generation, 91)
        XCTAssertNoThrow(try h.receiveIntent(commit(for: selection)).get())
        XCTAssertEqual(h.session.phase(), .ready)
        XCTAssertEqual(h.observer.ready, 1)
        XCTAssertTrue(h.observer.fatals.isEmpty)
        XCTAssertEqual(
            h.capability.peerInputPolicy,
            .remoteControl,
            "source policy must come from the committed peer profile, not the Mac sink intent"
        )
    }

    func testIntentV2SelectsExactPeerInputPolicyAndKeepsStandardViewOnly() throws {
        try requireCore()
        let rootIntent = resolvedIntent(role: .sink, projection: .mirror, inputPolicy: .remoteControl)
        let rootProfile = receiverRootProfile()

        for policy in [CollaborationInputPolicy.viewOnly, .remoteControl] {
            let h = try Harness(
                projection: .mirror,
                receiverIntent: rootIntent,
                receiverProfile: rootProfile
            )
            let profile = sourceIntentProfile(
                generation: 91,
                projection: .mirror,
                inputPolicy: policy
            )
            let offer = intentTransaction(
                kind: .offer,
                generation: 91,
                projection: .mirror,
                inputPolicy: policy
            )

            h.start()
            XCTAssertNoThrow(try h.receiveHello(version: 1, intentVersion: 2).get())
            XCTAssertNoThrow(try h.receiveIntentProfile(profile).get())
            XCTAssertNoThrow(try h.receiveIntent(offer).get())

            let selection = try XCTUnwrap(h.sentIntentTransactions.last)
            XCTAssertEqual(selection.resolvedIntent.inputPolicy, policy)
            XCTAssertNoThrow(try h.receiveIntent(commit(for: selection)).get())
            XCTAssertEqual(h.session.phase(), .ready)
            XCTAssertEqual(h.observer.ready, 1)
            XCTAssertEqual(h.capability.peerInputPolicy, policy)
            XCTAssertEqual(h.capability.intentBinding?.localIntent.inputPolicy, policy)
        }

        let standardIntent = resolvedIntent(role: .sink, projection: .mirror, inputPolicy: .viewOnly)
        let standard = try Harness(
            projection: .mirror,
            receiverIntent: standardIntent,
            receiverProfile: .init(exact: standardIntent)
        )
        standard.start()
        XCTAssertNoThrow(try standard.receiveHello(version: 1, intentVersion: 2).get())
        XCTAssertNoThrow(try standard.receiveIntentProfile(
            sourceIntentProfile(generation: 91, projection: .mirror, inputPolicy: .remoteControl)
        ).get())
        XCTAssertThrowsError(try standard.receiveIntent(intentTransaction(
            kind: .offer,
            generation: 91,
            projection: .mirror,
            inputPolicy: .remoteControl
        )).get())
        XCTAssertEqual(standard.observer.ready, 0)
        XCTAssertEqual(standard.session.phase(), .fatal)
        XCTAssertTrue(standard.sentIntentTransactions.isEmpty)
    }

    func testIntentV2StaleOfferFailsClosedAndCannotLaterReady() throws {
        try requireCore()
        let h = try Harness(projection: .extend)
        let profile = sourceIntentProfile(generation: 91, projection: .extend)

        h.start()
        XCTAssertNoThrow(try h.receiveHello(version: 1, intentVersion: 2).get())
        XCTAssertNoThrow(try h.receiveIntentProfile(profile).get())
        XCTAssertNoThrow(try h.receiveIntent(intentTransaction(
            kind: .offer, generation: 92, projection: .extend
        )).get())

        assertNeverReady(h)
        XCTAssertThrowsError(try h.receiveIntent(intentTransaction(
            kind: .offer, generation: 91, projection: .extend
        )).get())
        assertNeverReady(h)
    }

    func testIntentV2RejectsLegacyPendingBeforeBeginAndNeverReadies() throws {
        try requireCore()
        let h = try Harness(projection: .extend)
        h.start()
        XCTAssertNoThrow(try h.receive(legacyOffer(generation: 91)).get())
        XCTAssertNoThrow(try h.receiveIntentProfile(
            sourceIntentProfile(generation: 91, projection: .extend)
        ).get())
        XCTAssertNoThrow(try h.receiveHello(version: 1, intentVersion: 2).get())
        assertNeverReady(h)
    }

    func testIntentV2RejectsIdenticalDuplicateProfileAndNeverReadies() throws {
        try requireCore()
        let h = try Harness(projection: .extend)
        let profile = sourceIntentProfile(generation: 91, projection: .extend)
        h.start()
        XCTAssertNoThrow(try h.receiveIntentProfile(profile).get())
        XCTAssertNoThrow(try h.receiveIntentProfile(profile).get())
        XCTAssertNoThrow(try h.receiveHello(version: 1, intentVersion: 2).get())
        assertNeverReady(h)
    }

    func testIntentV2RejectsIdenticalDuplicateOfferSelectionAndCommit() throws {
        try requireCore()
        for kind in [
            PortableCapabilityIntentMessageKind.offer,
            .selection,
            .commit,
        ] {
            let h = try Harness(projection: .extend)
            let profile = sourceIntentProfile(generation: 91, projection: .extend)
            let transaction = intentTransaction(
                kind: kind, generation: 91, projection: .extend
            )
            h.start()
            XCTAssertNoThrow(try h.receiveIntentProfile(profile).get(), "kind=\(kind)")
            XCTAssertNoThrow(try h.receiveIntent(transaction).get(), "kind=\(kind)")
            XCTAssertNoThrow(try h.receiveIntent(transaction).get(), "kind=\(kind)")
            XCTAssertNoThrow(
                try h.receiveHello(version: 1, intentVersion: 2).get(),
                "kind=\(kind)"
            )
            assertNeverReady(h, message: "kind=\(kind)")
        }
    }

    func testIntentV2RejectsDuplicateOfferAfterSelectionAndCannotLaterReady() throws {
        try requireCore()
        let h = try Harness(projection: .extend)
        let offer = intentTransaction(kind: .offer, generation: 91, projection: .extend)
        h.start()
        XCTAssertNoThrow(try h.receiveHello(version: 1, intentVersion: 2).get())
        XCTAssertNoThrow(try h.receiveIntentProfile(
            sourceIntentProfile(generation: 91, projection: .extend)
        ).get())
        XCTAssertNoThrow(try h.receiveIntent(offer).get())
        let selection = try XCTUnwrap(h.sentIntentTransactions.last)

        XCTAssertNoThrow(try h.receiveIntent(offer).get())
        XCTAssertThrowsError(try h.receiveIntent(commit(for: selection)).get())
        XCTAssertEqual(h.observer.ready, 0)
        XCTAssertEqual(h.session.phase(), .fatal)
        XCTAssertEqual(h.observer.fatals.count, 1)
        XCTAssertEqual(h.sentIntentTransactions, [selection])
    }

    private func offerer(
        generation: UInt64,
        projection: PortableCapabilityProjection
    ) throws -> PortableCapabilityRuntime {
        try PortableCapabilityRuntime(configuration: .init(
            generation: PortableCapabilityGeneration(rawValue: generation)!,
            side: .offerer,
            localRole: .host,
            desiredPeerRole: .receiver,
            projection: projection,
            transport: .tcp,
            authorizedCapabilities: [
                .mediaHost, .init(projection: projection), .transportTCP,
            ]
        ))
    }

    private func sent(_ effects: [PortableCapabilityEffect]) throws
        -> PortableCapabilityMessage {
        for effect in effects {
            if case .send(let message) = effect { return message }
        }
        throw XCTSkip("expected portable offerer send effect")
    }

    private func sourceIntentProfile(
        generation: UInt64,
        projection: PortableCapabilityProjection,
        inputPolicy: CollaborationInputPolicy = .remoteControl
    ) -> PortableCapabilityIntentProductAdvertisement {
        let intent = resolvedIntent(
            role: .source,
            projection: projection,
            inputPolicy: inputPolicy
        )
        return .init(
            generation: generation,
            senderRole: .source,
            productProfile: .init(exact: intent)
        )
    }

    private func intentTransaction(
        kind: PortableCapabilityIntentMessageKind,
        generation: UInt64,
        projection: PortableCapabilityProjection,
        inputPolicy: CollaborationInputPolicy = .remoteControl
    ) -> PortableCapabilityIntentMessage {
        let role: PortableCapabilityIntentRole = kind == .offer ? .source : .sink
        let intent = resolvedIntent(role: role, projection: projection, inputPolicy: inputPolicy)
        return .init(
            kind: kind,
            generation: generation,
            negotiationVersion: 2,
            offererRole: .source,
            selectorRole: .sink,
            projection: intent.sourceTopology,
            transport: intent.transportPreference,
            resolvedIntent: intent
        )
    }

    private func commit(
        for selection: PortableCapabilityIntentMessage
    ) -> PortableCapabilityIntentMessage {
        .init(
            kind: .commit,
            generation: selection.generation,
            negotiationVersion: selection.negotiationVersion,
            offererRole: selection.offererRole,
            selectorRole: selection.selectorRole,
            projection: selection.projection,
            transport: selection.transport,
            resolvedIntent: selection.resolvedIntent
        )
    }

    private func resolvedIntent(
        role: PortableCapabilityIntentRole,
        projection: PortableCapabilityProjection,
        inputPolicy: CollaborationInputPolicy = .remoteControl
    ) -> PortableCapabilityIntentResolved {
        let topology: PortableCapabilityIntentSourceTopology
        switch projection {
        case .extend: topology = .extend
        case .mirror: topology = .mirror
        case .primary: topology = .primary
        }
        return .init(
            localRole: role,
            sourceTopology: topology,
            sinkPresentation: .windowed,
            inputPolicy: inputPolicy,
            transportPreference: .reliable,
            topology: .direct
        )
    }

    private func receiverRootProfile() -> PortableCapabilityIntentProductProfile {
        .init(
            localRoles: [.sink],
            sourceTopologies: [.mirror],
            sinkPresentations: [.windowed],
            inputPolicies: [.viewOnly, .remoteControl],
            transportPreferences: [.reliable],
            topologies: [.direct]
        )
    }

    private func legacyOffer(generation: UInt64) -> PortableCapabilityMessage {
        .init(
            kind: .offer,
            generation: PortableCapabilityGeneration(rawValue: generation)!,
            negotiationVersion: 1,
            authorizedCapabilities: [.mediaHost, .projectionExtend, .transportTCP],
            offererRole: .host,
            selectorRole: .receiver,
            projection: .extend,
            transport: .tcp
        )
    }

    private func assertNeverReady(
        _ harness: Harness,
        message: String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(harness.observer.ready, 0, message, file: file, line: line)
        XCTAssertEqual(harness.session.phase(), .fatal, message, file: file, line: line)
        XCTAssertEqual(harness.observer.fatals.count, 1, message, file: file, line: line)
        XCTAssertTrue(harness.sentIntentTransactions.isEmpty, message, file: file, line: line)
    }

    private func requireCore() throws {
        guard PortableCapabilityRuntime.usesPortableCore,
              PortableSessionRuntime.usesPortableCore else {
            throw XCTSkip("active Rust capability/Session ABIs are disabled")
        }
    }
}

private final class CapabilityOwnerTransport: MacPrivateResponderOwnerTransportSending {
    var inspection = MacPrivateResponderOwnerTransportInspection.available
    var sent = [Data]()
    var released = 0

    func inspect(
        owner: MacReceiverTransportOwnerID,
        wireGeneration: MacReceiverWireGeneration,
        completion: @escaping (MacPrivateResponderOwnerTransportInspection) -> Void
    ) {
        completion(inspection)
        completion(inspection)
    }

    func send(
        _ data: Data,
        to owner: MacReceiverTransportOwnerID,
        completion: @escaping (MacReceiverTransportOwnerID, MacReceiverTransportSendResult) -> Void
    ) {
        sent.append(data)
        completion(owner, .sent)
        completion(owner, .sent)
    }

    func release(
        owner: MacReceiverTransportOwnerID,
        completion: ((MacReceiverTransportCommandResult) -> Void)?
    ) {
        released += 1
        completion?(.applied)
    }
}

private final class CapabilityIntegrationObserver: MacPrivateResponderSessionObserving {
    var ready = 0
    var fatals = [PortableSessionFatalReason]()
    func sessionReady(generation: PortableSessionGeneration) { ready += 1 }
    func sessionStreaming(generation: PortableSessionGeneration) {}
    func sessionClosed(generation: PortableSessionGeneration) {}
    func sessionFatal(
        generation: PortableSessionGeneration,
        reason: PortableSessionFatalReason
    ) { fatals.append(reason) }
}

private final class CapabilityWireHarness {
    let context: MacPrivateSessionControlWireContext
    let ownerTransport = CapabilityOwnerTransport()
    let observer = CapabilityIntegrationObserver()
    let capability: MacPrivateResponderCapabilityDriver
    let adapter: MacPrivateResponderOwnerTransportAdapter
    let session: MacPrivateResponderSessionDriver
    let coordinator: MacPrivateResponderSessionCoordinator

    init(
        projection: PortableCapabilityProjection,
        receiverIntent: PortableCapabilityIntentResolved? = nil,
        receiverProfile: PortableCapabilityIntentProductProfile? = nil
    ) throws {
        let generation = PortableSessionGeneration(rawValue: 41)!
        context = .init(
            owner: MacReceiverTransportOwnerID(rawValue: 7)!,
            wireGeneration: MacReceiverWireGeneration(rawValue: 70)!,
            sessionGeneration: generation
        )
        adapter = MacPrivateResponderOwnerTransportAdapter(
            transport: ownerTransport,
            context: context
        )
        capability = try MacPrivateResponderCapabilityDriver(configuration: .init(
            localRole: .receiver,
            desiredPeerRole: .host,
            projection: projection,
            authorizedCapabilities: [
                .mediaReceiver, .init(projection: projection), .transportTCP,
            ],
            collaborationIntent: receiverIntent?.draft,
            intentProductProfile: receiverProfile
        ))
        let log = ResponderDriverTestLog()
        session = try MacPrivateResponderSessionDriver(
            configuration: .init(
                generation: generation,
                firstOperationID: PortableSessionOperationID(rawValue: 100)!,
                localEnrollmentKey: PortableSessionArtifactID(rawValue: 60)!,
                side: .responder,
                mediaRole: .receiver,
                origin: .trustedLocal,
                localIdentity: try PortableSessionIdentity("mac-sink")
            ),
            transport: adapter,
            timer: FakeResponderTimer(),
            credentialStore: FakeResponderCredentialStore(),
            approval: FakeResponderApproval(),
            cryptography: FakeResponderCrypto(),
            admission: FakeResponderAdmission(log: log),
            capability: capability,
            observer: observer
        )
        coordinator = try MacPrivateResponderSessionCoordinator(
            context: context,
            session: session,
            capability: capability,
            capabilityOutbound: adapter
        )
    }

    func start() { coordinator.start() }

    func receive(
        _ message: PortableCapabilityMessage
    ) -> Result<MacPrivateSessionControlEvent, MacPrivateResponderSessionCoordinatorFailure> {
        coordinator.receive(.control(flags: 0, payload: Self.sourcePayload(message)))
    }

    func receiveHello(
        version: UInt16?,
        intentVersion: UInt16? = nil
    ) -> Result<MacPrivateSessionControlEvent, MacPrivateResponderSessionCoordinatorFailure> {
        var fields = [
            "\"type\":\"hello\"", "\"peerId\":\"pad-host\"",
            "\"desiredRole\":\"host\"", "\"projectionMode\":\"extend\"",
        ]
        if let version { fields.append("\"capabilityNegotiationVersion\":\(version)") }
        if let intentVersion {
            fields.append("\"capabilityIntentNegotiationVersion\":\(intentVersion)")
        }
        return coordinator.receive(.control(
            flags: 0,
            payload: Data(("{" + fields.joined(separator: ",") + "}").utf8)
        ))
    }

    func receiveIntentProfile(
        _ message: PortableCapabilityIntentProductAdvertisement
    ) -> Result<MacPrivateSessionControlEvent, MacPrivateResponderSessionCoordinatorFailure> {
        coordinator.receive(.control(
            flags: 0,
            payload: Data(try! PortableCapabilityIntentProfileWireCodec.encode(message).utf8)
        ))
    }

    func receiveIntent(
        _ message: PortableCapabilityIntentMessage
    ) -> Result<MacPrivateSessionControlEvent, MacPrivateResponderSessionCoordinatorFailure> {
        coordinator.receive(.control(
            flags: 0,
            payload: Data(try! PortableCapabilityIntentWireCodec.encode(message).utf8)
        ))
    }

    var sentCapabilities: [PortableCapabilityMessage] {
        ownerTransport.sent.compactMap { record in
            guard let frame = try? FrameDecoder().push(record).first,
                  let event = try? MacPrivateSessionControlWireCodec.decode(frame.payload),
                  case .capability(let message) = event else { return nil }
            return message
        }
    }

    var sentIntentTransactions: [PortableCapabilityIntentMessage] {
        ownerTransport.sent.compactMap { record in
            guard let frame = try? FrameDecoder().push(record).first,
                  let event = try? MacPrivateSessionControlWireCodec.decode(frame.payload),
                  case .capabilityIntent(let message) = event else { return nil }
            return message
        }
    }

    private static func sourcePayload(_ message: PortableCapabilityMessage) -> Data {
        try! PortableCapabilityWireCodec.encodeData(message)
    }
}

private typealias Harness = CapabilityWireHarness
