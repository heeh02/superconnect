import Foundation
import XCTest
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

final class MacPrivateReceiverConnectionRuntimeTests: XCTestCase {
    func testEarlyHelloStartsSessionBeforeSocketReceiveAndReadyRoutesPostReadyFacts() throws {
        try requireCore()
        let h = try Harness(maxPending: 2)
        h.sockets.onSocketCreated = { socket in
            socket.onStart = {
                h.observations.timeline.append("socket-start")
                socket.reportReceived(controlRecord(h.helloPayload()))
            }
        }

        let (socket, context) = h.accept()
        XCTAssertEqual(h.observations.timeline.prefix(2), ["owner-opened", "socket-start"])
        XCTAssertTrue(h.observations.timeline.contains("session-ready"))
        XCTAssertEqual(h.snapshot().owners[context.owner]?.sessionPhase, .ready)
        XCTAssertEqual(h.snapshot().owners[context.owner]?.transportPhase, .active)
        XCTAssertEqual(h.capabilityLog.values.count, 1)
        XCTAssertEqual(h.capabilityLog.values[0].observedVersions.count, 1)
        XCTAssertEqual(h.capabilityLog.values[0].observedVersions[0], 1)
        XCTAssertEqual(h.capabilityLog.values[0].requests.count, 1)

        let postReadyPayloads = [
            Data(#"{"type":"bye"}"#.utf8),
            Data(#"{"type":"ping","time":7}"#.utf8),
            Data(#"{"type":"video_config","codec":"hevc"}"#.utf8),
        ]
        socket.reportReceived(postReadyPayloads.reduce(into: Data()) {
            $0.append(controlRecord($1))
        })
        h.idle()
        XCTAssertEqual(h.observations.postReady.map(\.context), [context, context, context])
        XCTAssertEqual(h.observations.postReady.map(\.payload), postReadyPayloads)
        XCTAssertEqual(h.snapshot().owners[context.owner]?.sessionPhase, .ready)

        let fields = validFields(sourceFrameID: 71, epoch: 9_001)
        let accessUnit = Data([0, 0, 0, 1, 0x26, 0xaa])
        let media = FrameCodec.encode(channel: .input, payload: Data([2, 3]))
            + FrameCodec.encode(
                channel: .video,
                flags: .keyframe,
                payload: VideoFrameMeta.encode(
                    fields,
                    wireVersion: VideoFrameMeta.latestVersion
                ) + accessUnit
            )
        socket.reportReceived(media)
        h.idle()
        XCTAssertEqual(h.observations.admitted.map(\.context), [context, context])
        XCTAssertEqual(h.observations.admitted.map(\.frame), [
            .input(flags: 0, payload: Data([2, 3])),
            .video(flags: 1, meta: fields, accessUnit: accessUnit),
        ])

        h.runtime.streamingStarted(context: context)
        h.runtime.streamingStarted(context: context)
        let stale = MacPrivateSessionControlWireContext(
            owner: context.owner,
            wireGeneration: context.wireGeneration,
            sessionGeneration: PortableSessionGeneration(
                rawValue: context.sessionGeneration.rawValue + 1
            )!
        )
        h.runtime.streamingStarted(context: stale)
        h.idle()
        XCTAssertEqual(h.snapshot().owners[context.owner]?.sessionPhase, .streaming)
        XCTAssertEqual(h.observations.events.filter {
            guard case .sessionStreaming(let value) = $0 else { return false }
            return value == context
        }.count, 1)
        XCTAssertEqual(socket.closeCount, 0)
    }

    func testActiveOwnerSurvivesMalformedPendingOwner() throws {
        try requireCore()
        let h = try Harness(maxPending: 2)
        let (activeSocket, active) = h.accept()
        let (badSocket, bad) = h.accept()
        activeSocket.reportReceived(controlRecord(h.helloPayload()))
        h.idle()
        XCTAssertEqual(h.snapshot().owners[active.owner]?.transportPhase, .active)
        XCTAssertEqual(h.snapshot().owners[bad.owner]?.transportPhase, .pending)

        let malformed = Data(#"{"type":"hello","peerId":"a","peerId":"b"}"#.utf8)
        badSocket.reportReceived(controlRecord(malformed))
        h.idle()

        XCTAssertEqual(activeSocket.closeCount, 0)
        XCTAssertEqual(badSocket.closeCount, 1)
        XCTAssertEqual(Set(h.snapshot().owners.keys), [active.owner])
        XCTAssertTrue(h.observations.events.contains {
            guard case .ownerFailed(let context, .control(.wire(.duplicateField))) = $0 else {
                return false
            }
            return context == bad
        })
    }

    func testEarlyVideoAndInputFailClosedOnlyTheirOwners() throws {
        try requireCore()
        let h = try Harness(maxPending: 2)
        let (inputSocket, inputContext) = h.accept()
        inputSocket.reportReceived(FrameCodec.encode(channel: .input, payload: Data([1])))
        h.idle()
        XCTAssertEqual(inputSocket.closeCount, 1)
        XCTAssertNil(h.snapshot().owners[inputContext.owner])

        let (videoSocket, videoContext) = h.accept()
        let fields = validFields(sourceFrameID: 2, epoch: 2)
        videoSocket.reportReceived(FrameCodec.encode(
            channel: .video,
            flags: .keyframe,
            payload: VideoFrameMeta.encode(
                fields,
                wireVersion: VideoFrameMeta.latestVersion
            ) + Data([0, 0, 0, 1, 0x26])
        ))
        h.idle()
        XCTAssertEqual(videoSocket.closeCount, 1)
        XCTAssertNil(h.snapshot().owners[videoContext.owner])
        XCTAssertEqual(h.observations.admitted.count, 0)

        let earlyKinds = h.observations.events.compactMap { event -> MacPrivateReceiverFrameKind? in
            guard case .ownerFailed(_, .sessionNotReady(let kind, _)) = event else { return nil }
            return kind
        }
        XCTAssertEqual(earlyKinds, [.input, .video])
    }

    func testDisconnectAndMalformedReleaseOnlyExactOwnersOnce() throws {
        try requireCore()
        let h = try Harness(maxPending: 2)
        let (keptSocket, kept) = h.accept()
        let (closedSocket, closed) = h.accept()
        closedSocket.reportClosed("peer reset")
        h.idle()

        XCTAssertEqual(closedSocket.closeCount, 0)
        XCTAssertEqual(keptSocket.closeCount, 0)
        XCTAssertEqual(Set(h.snapshot().owners.keys), [kept.owner])
        XCTAssertEqual(h.observations.releaseCount(for: closed), 1)
        XCTAssertEqual(h.observations.releaseCount(for: kept), 0)
    }

    func testCachedCredentialCloseReachesServiceBeforeExactOwnerRelease() throws {
        try requireCore()
        let h = try Harness(
            maxPending: 1,
            origin: .mutualAuthenticationRequired,
            credentialRead: .present(Data(repeating: 0x22, count: 32))
        )
        let (socket, context) = h.accept()
        socket.reportReceived(controlRecord(h.authenticatedHelloPayload()))
        h.idle()
        XCTAssertEqual(
            h.snapshot().owners[context.owner]?.sessionPhase,
            .mutualAuth,
            "events before close: \(h.observations.events)"
        )

        socket.reportClosed()
        h.idle()

        let failures = h.observations.events.compactMap { event -> MacPrivateReceiverCachedCredentialFailure? in
            guard case .cachedCredentialAuthenticationFailed(let failure) = event else { return nil }
            return failure
        }
        XCTAssertEqual(failures, [.init(
            context: context,
            peer: try PortableSessionIdentity("pad-host")
        )])
        let failureIndex = try XCTUnwrap(h.observations.events.firstIndex {
            if case .cachedCredentialAuthenticationFailed = $0 { true } else { false }
        })
        let releaseIndex = try XCTUnwrap(h.observations.events.firstIndex {
            guard case .ownerReleased(let candidate, _) = $0 else { return false }
            return candidate == context
        })
        XCTAssertLessThan(failureIndex, releaseIndex)
        XCTAssertNil(h.snapshot().owners[context.owner])
    }

    func testReconnectAllocatesNewSessionGenerationAndRejectsStaleRelease() throws {
        try requireCore()
        let h = try Harness(maxPending: 1)
        let (firstSocket, first) = h.accept()
        XCTAssertEqual(h.release(first), .applied)
        h.idle()
        XCTAssertEqual(firstSocket.closeCount, 1)
        XCTAssertEqual(h.observations.releaseCount(for: first), 1)

        let (secondSocket, second) = h.accept()
        XCTAssertGreaterThan(
            second.sessionGeneration.rawValue,
            first.sessionGeneration.rawValue
        )
        let stale = MacPrivateSessionControlWireContext(
            owner: second.owner,
            wireGeneration: second.wireGeneration,
            sessionGeneration: first.sessionGeneration
        )
        XCTAssertEqual(h.release(stale), .staleGeneration)
        h.idle()
        XCTAssertEqual(secondSocket.closeCount, 0)
        XCTAssertNotNil(h.snapshot().owners[second.owner])

        XCTAssertEqual(h.release(second), .applied)
        h.idle()
        XCTAssertEqual(secondSocket.closeCount, 1)
        XCTAssertEqual(h.observations.releaseCount(for: second), 1)
    }

    func testGenerationExhaustionRejectsOnlyNewOwnerWithTypedReason() throws {
        try requireCore()
        let h = try Harness(maxPending: 2, firstSessionGeneration: UInt64.max)
        let (_, retained) = h.accept()
        let rejectedSocket = h.sockets.accept(route: .wired)
        h.idle()

        XCTAssertEqual(rejectedSocket.closeCount, 1)
        XCTAssertEqual(Set(h.snapshot().owners.keys), [retained.owner])
        XCTAssertTrue(h.observations.events.contains { event in
            guard case .ownerRejected(let owner, let wire, .generationExhausted) = event else {
                return false
            }
            return owner.rawValue == 2 && wire.rawValue == 2
        })
    }

    func testRequestKeyframeIsExactAndLateDuplicateCompletionCannotTouchReconnect() throws {
        try requireCore()
        let h = try Harness(maxPending: 1)
        let (socket, first) = h.accept()
        socket.reportReceived(controlRecord(h.helloPayload()))
        h.idle()
        socket.autoCompleteSends = false
        var results = [MacPrivateReceiverConnectionCommandResult]()

        h.runtime.requestKeyframe(context: first) { results.append($0) }
        h.idle()
        let frame = try XCTUnwrap(try FrameDecoder().push(try XCTUnwrap(socket.sent.last)).first)
        XCTAssertEqual(frame.channel, Channel.control.rawValue)
        XCTAssertEqual(frame.flags, 0)
        XCTAssertEqual(frame.payload, Data(#"{"type":"request_keyframe"}"#.utf8))

        XCTAssertEqual(h.release(first), .applied)
        let (replacementSocket, replacement) = h.accept()
        socket.completeNextSend()
        socket.completeNextSend(error: "duplicate")
        h.idle()

        XCTAssertTrue(results.isEmpty, "retired completion must be inert")
        XCTAssertNotEqual(replacement.sessionGeneration, first.sessionGeneration)
        XCTAssertEqual(replacementSocket.closeCount, 0)
        XCTAssertNotNil(h.snapshot().owners[replacement.owner])
    }

    func testRequestKeyframeSendFailureReturnsOnlyForExactLiveContext() throws {
        try requireCore()
        let h = try Harness(maxPending: 1)
        let (socket, context) = h.accept()
        socket.reportReceived(controlRecord(h.helloPayload()))
        h.idle()
        socket.nextSendError = "write failed"
        let done = XCTestExpectation(description: "keyframe feedback failed")
        var result: MacPrivateReceiverConnectionCommandResult?

        h.runtime.requestKeyframe(context: context) { result = $0; done.fulfill() }
        XCTAssertEqual(XCTWaiter().wait(for: [done], timeout: 2), .completed)
        XCTAssertEqual(result, .failedClosed)
        XCTAssertNotNil(h.snapshot().owners[context.owner])
    }

    func testReadyPongUsesCanonicalControlAndExactSessionOwner() throws {
        try requireCore()
        let h = try Harness(maxPending: 1)
        let (socket, context) = h.accept()
        socket.reportReceived(controlRecord(h.helloPayload()))
        h.idle()

        var result: MacPrivateReceiverConnectionCommandResult?
        h.runtime.sendPong(context: context, sequence: 7, t0: 123) { result = $0 }
        h.idle()
        XCTAssertEqual(result, .applied)

        let frame = try XCTUnwrap(try FrameDecoder().push(
            try XCTUnwrap(socket.sent.last)
        ).first)
        XCTAssertEqual(frame.channel, Channel.control.rawValue)
        XCTAssertEqual(frame.flags, 0)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(
            with: frame.payload,
            options: [.fragmentsAllowed]
        ) as? [String: Any])
        XCTAssertEqual(object["type"] as? String, "pong")
        XCTAssertEqual(object["seq"] as? NSNumber, 7)
        XCTAssertEqual(object["t0"] as? NSNumber, 123)
        XCTAssertGreaterThan((object["t1"] as? NSNumber)?.uint64Value ?? 0, 0)
        let sentCount = socket.sent.count

        let stale = MacPrivateSessionControlWireContext(
            owner: context.owner,
            wireGeneration: context.wireGeneration,
            sessionGeneration: PortableSessionGeneration(
                rawValue: context.sessionGeneration.rawValue + 1
            )!
        )
        var staleResult: MacPrivateReceiverConnectionCommandResult?
        h.runtime.sendPong(context: stale, sequence: 8, t0: 124) { staleResult = $0 }
        h.idle()
        XCTAssertEqual(staleResult, .staleGeneration)
        XCTAssertEqual(socket.sent.count, sentCount, "stale context must not send a second record")
    }

    private func requireCore() throws {
        guard PortableSessionRuntime.usesPortableCore,
              PortableListenerLifecycleRuntime.usesPortableCore,
              PortableAdmissionRuntime.usesPortableCore else {
            throw XCTSkip("active Rust receiver/session ABIs are disabled")
        }
    }
}

private final class ConnectionObservations {
    var timeline = [String]()
    var events = [MacPrivateReceiverConnectionEvent]()
    var admitted = [MacPrivateReceiverAdmittedFrame]()
    var postReady = [MacPrivateReceiverPostReadyControl]()

    func record(_ event: MacPrivateReceiverConnectionEvent) {
        events.append(event)
        switch event {
        case .ownerOpened: timeline.append("owner-opened")
        case .sessionReady: timeline.append("session-ready")
        default: break
        }
    }

    func releaseCount(for context: MacPrivateSessionControlWireContext) -> Int {
        events.filter {
            guard case .ownerReleased(let candidate, _) = $0 else { return false }
            return candidate == context
        }.count
    }
}

private final class Harness {
    let observations = ConnectionObservations()
    let capabilityLog = ConnectionCapabilityLog()
    let runtime: MacPrivateReceiverConnectionRuntime
    let sockets: FakeReceiverTransportSocketDriver

    init(
        maxPending: UInt32,
        firstSessionGeneration: UInt64 = 41,
        origin: PortableSessionOrigin = .trustedLocal,
        credentialRead: MacPrivateResponderCredentialRead = .missing
    ) throws {
        var socketDriver: FakeReceiverTransportSocketDriver?
        let configuration = MacPrivateReceiverConnectionConfiguration(
            transport: try .init(
                wired: .init(port: 0, networkScope: .allInterfaces),
                wireless: nil,
                maximumPendingClients: maxPending,
                retryDelaysMs: [5]
            ),
            firstSessionGeneration: PortableSessionGeneration(
                rawValue: firstSessionGeneration
            )!,
            firstOperationID: PortableSessionOperationID(rawValue: 100)!,
            localEnrollmentKey: PortableSessionArtifactID(rawValue: 60)!,
            origin: origin,
            mediaRole: .receiver,
            localIdentity: try PortableSessionIdentity("mac-sink")
        )
        let dependencies = MacPrivateReceiverConnectionDependencies(
            makeTimer: { _ in FakeResponderTimer() },
            makeCredentialStore: { _ in
                let store = FakeResponderCredentialStore()
                store.read = credentialRead
                return store
            },
            makeApproval: { _ in FakeResponderApproval() },
            makeCryptography: { _ in FakeResponderCrypto() },
            makeCapability: { [capabilityLog] _ in
                let value = FakeResponderCapability()
                capabilityLog.values.append(value)
                return value
            }
        )
        runtime = try MacPrivateReceiverConnectionRuntime(
            configuration: configuration,
            dependencies: dependencies,
            callbacks: .init(
                onEvent: { [observations] in observations.record($0) },
                onAdmittedFrame: { [observations] in observations.admitted.append($0) },
                onPostReadyControl: { [observations] in observations.postReady.append($0) }
            ),
            socketDriverFactory: { queue in
                let value = FakeReceiverTransportSocketDriver(queue: queue)
                socketDriver = value
                return value
            },
            transportTimerDriverFactory: FakeReceiverTransportTimerDriver.init(queue:),
            wireIngressMode: .legacyDecoded
        )
        sockets = try XCTUnwrap(socketDriver)
        runtime.start()
        idle()
        sockets.reportListenerReady(route: .wired)
        idle()
    }

    func accept() -> (FakeReceiverTransportSocket, MacPrivateSessionControlWireContext) {
        let before = observations.events.count
        let socket = sockets.accept(route: .wired)
        idle()
        let opened: [MacPrivateSessionControlWireContext] = observations.events
            .dropFirst(before).compactMap { event in
            guard case .ownerOpened(let context) = event else { return nil }
            return context
        }
        let context = opened.first!
        return (socket, context)
    }

    func idle() { runtime.waitUntilIdleForTesting() }

    func snapshot() -> MacPrivateReceiverConnectionSnapshot {
        let done = XCTestExpectation(description: "connection snapshot")
        var result: MacPrivateReceiverConnectionSnapshot?
        runtime.snapshot { result = $0; done.fulfill() }
        XCTWaiter().wait(for: [done], timeout: 2)
        return try! XCTUnwrap(result)
    }

    func release(
        _ context: MacPrivateSessionControlWireContext
    ) -> MacPrivateReceiverConnectionCommandResult {
        let done = XCTestExpectation(description: "connection release")
        var result: MacPrivateReceiverConnectionCommandResult?
        runtime.release(context: context) { result = $0; done.fulfill() }
        XCTWaiter().wait(for: [done], timeout: 2)
        return try! XCTUnwrap(result)
    }

    func helloPayload() -> Data {
        Data(#"{"type":"hello","role":"mac","protocolVersion":2,"frameMetaVersion":2,"app":"superconnect","peerId":"pad-host","platform":"macos","supportedRoles":["host"],"desiredRole":"host","projectionMode":"extend","capabilityNegotiationVersion":1}"#.utf8)
    }

    func authenticatedHelloPayload() -> Data {
        let key = (Data([4]) + Data(repeating: 0x12, count: 64)).base64EncodedString()
        return Data(#"{"type":"hello","role":"mac","protocolVersion":2,"authVersion":1,"recordVersion":1,"frameMetaVersion":2,"app":"superconnect","peerId":"pad-host","platform":"android","supportedRoles":["host"],"desiredRole":"host","projectionMode":"extend","capabilityNegotiationVersion":1,"ephPub":"\#(key)"}"#.utf8)
    }
}

private final class ConnectionCapabilityLog {
    var values = [FakeResponderCapability]()
}

private func controlRecord(_ payload: Data) -> Data {
    FrameCodec.encode(channel: .control, payload: payload)
}

private func validFields(sourceFrameID: UInt32, epoch: UInt64) -> VideoFrameMeta.Fields {
    .init(
        isSynthetic: false,
        isKeyframe: true,
        sourceFrameID: sourceFrameID,
        captureTimeMs: 123,
        accessUnitSeq: 7,
        streamEpoch: epoch
    )
}
