import Foundation
import XCTest
@testable import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

final class MacPrivateResponderOwnerTransportAdapterTests: XCTestCase {
    func testOpenRequiresExactLiveOwnerAndWireGenerationWithoutClaimingAuthentication() throws {
        let transport = FakeResponderOwnerTransport()
        let context = wireContext(owner: 7, wire: 70, session: 41)
        transport.liveOwners[context.owner] = context.wireGeneration
        let adapter = MacPrivateResponderOwnerTransportAdapter(
            transport: transport,
            context: context
        )
        bindTestFrameSealer(adapter)

        let operation = operationContext(session: 41, operation: 3)
        let opened = operationResult { adapter.open(context: operation, completion: $0) }
        XCTAssertNoThrow(try opened.result.get())
        XCTAssertEqual(opened.context, operation)
        XCTAssertTrue(transport.sends.isEmpty)
        XCTAssertTrue(transport.releases.isEmpty)

        transport.liveOwners.removeAll()
        let missing = operationResult { adapter.open(context: operation, completion: $0) }
        XCTAssertEqual(platformCode(missing.result), "owner_unavailable")

        transport.liveOwners[context.owner] = MacReceiverWireGeneration(rawValue: 71)!
        let stale = operationResult { adapter.open(context: operation, completion: $0) }
        XCTAssertEqual(platformCode(stale.result), "stale_wire_generation")
    }

    func testSendFailsClosedUntilSecureFrameSealerIsBound() {
        let transport = FakeResponderOwnerTransport(autoCompleteSends: true)
        let context = wireContext(owner: 8, wire: 80, session: 41)
        transport.liveOwners[context.owner] = context.wireGeneration
        let adapter = MacPrivateResponderOwnerTransportAdapter(
            transport: transport,
            context: context
        )
        let message = MacPrivateResponderHelloAck(
            generation: context.sessionGeneration,
            identity: "mac-sink",
            mediaRole: .receiver,
            authVersion: nil,
            challenge: nil,
            enrollment: false,
            localEnrollmentPublicKey: nil
        )

        let result = generationResult { adapter.sendHelloAck(message, completion: $0) }
        XCTAssertEqual(platformCode(result.result), "secure_frame_sealer_unbound")
        XCTAssertTrue(transport.sends.isEmpty)
    }

    func testTypedCommandsProduceCompleteControlRecordsForTheSameOwner() throws {
        let transport = FakeResponderOwnerTransport(autoCompleteSends: true)
        let context = wireContext(owner: 9, wire: 90, session: 41)
        transport.liveOwners[context.owner] = context.wireGeneration
        let adapter = MacPrivateResponderOwnerTransportAdapter(
            transport: transport,
            context: context
        )
        bindTestFrameSealer(adapter)
        let operation = operationContext(session: 41, operation: 8)
        let hello = MacPrivateResponderHelloAck(
            generation: context.sessionGeneration,
            identity: "mac-sink",
            mediaRole: .receiver,
            frameMetaVersion: 2,
            authVersion: 1,
            challenge: Data(repeating: 1, count: 32),
            enrollment: true,
            localEnrollmentPublicKey: Data([4]) + Data(repeating: 5, count: 64)
        )
        let enrollment = MacPrivateResponderPairSecretEnvelope(
            encryptedSecret: Data(repeating: 6, count: 48),
            salt: Data(repeating: 9, count: 16),
            nonce: Data(repeating: 11, count: 12)
        )
        let auth = MacPrivateResponderFinalAuthAck(
            context: operation,
            proof: Data(repeating: 13, count: 32)
        )
        let final = MacPrivateResponderFinalHelloAck(
            context: operation,
            identity: "mac-sink",
            mediaRole: .receiver,
            frameMetaVersion: 2
        )

        XCTAssertNoThrow(try generationResult {
            adapter.sendHelloAck(hello, completion: $0)
        }.result.get())
        XCTAssertNoThrow(try generationResult {
            adapter.sendEnrollment(
                envelope: enrollment,
                generation: context.sessionGeneration,
                completion: $0
            )
        }.result.get())
        XCTAssertNoThrow(try operationResult {
            adapter.submitFinalAuthAck(auth, completion: $0)
        }.result.get())
        XCTAssertNoThrow(try operationResult {
            adapter.submitFinalHelloAck(final, completion: $0)
        }.result.get())

        XCTAssertEqual(transport.sends.map(\.owner), Array(repeating: context.owner, count: 4))
        let commands: [MacPrivateResponderSessionOutboundControl] = [
            .helloAck(hello),
            .pairSecret(.init(
                generation: context.sessionGeneration,
                encryptedSecret: enrollment.encryptedSecret,
                salt: enrollment.salt,
                nonce: enrollment.nonce
            )),
            .authAck(auth),
            .finalHelloAck(final),
        ]
        for (send, command) in zip(transport.sends, commands) {
            let frames = try FrameDecoder().push(send.data)
            XCTAssertEqual(frames.count, 1)
            XCTAssertEqual(frames[0].channel, Channel.control.rawValue)
            XCTAssertEqual(frames[0].flags, 0)
            XCTAssertEqual(
                frames[0].payload,
                try MacPrivateSessionControlWireCodec.encode(
                    command,
                    expectedSessionGeneration: context.sessionGeneration
                )
            )
        }
    }

    func testSendCompletionMustMatchOwnerAndCompletesExactlyOnce() throws {
        let transport = FakeResponderOwnerTransport()
        let context = wireContext(owner: 5, wire: 50, session: 41)
        transport.liveOwners[context.owner] = context.wireGeneration
        let adapter = MacPrivateResponderOwnerTransportAdapter(
            transport: transport,
            context: context
        )
        bindTestFrameSealer(adapter)
        let message = MacPrivateResponderHelloAck(
            generation: context.sessionGeneration,
            identity: "mac",
            mediaRole: .receiver,
            authVersion: nil,
            challenge: nil,
            enrollment: false,
            localEnrollmentPublicKey: nil
        )
        var completions = [MacPrivateResponderGenerationCompletion<Void>]()
        adapter.sendHelloAck(message) { completions.append($0) }
        XCTAssertEqual(transport.sends.count, 1)

        let callback = transport.sends[0].completion
        callback(context.owner, .failed("write_failed"))
        callback(context.owner, .sent)
        XCTAssertEqual(completions.count, 1)
        XCTAssertEqual(completions[0].generation, context.sessionGeneration)
        XCTAssertEqual(platformCode(completions[0].result), "send_failed:write_failed")

        let secondTransport = FakeResponderOwnerTransport()
        secondTransport.liveOwners[context.owner] = context.wireGeneration
        let second = MacPrivateResponderOwnerTransportAdapter(
            transport: secondTransport,
            context: context
        )
        bindTestFrameSealer(second)
        var mismatched = [MacPrivateResponderGenerationCompletion<Void>]()
        second.sendHelloAck(message) { mismatched.append($0) }
        secondTransport.sends[0].completion(
            MacReceiverTransportOwnerID(rawValue: 6)!,
            .sent
        )
        secondTransport.sends[0].completion(context.owner, .sent)
        XCTAssertEqual(mismatched.count, 1)
        XCTAssertEqual(platformCode(mismatched[0].result), "send_owner_mismatch")
    }

    func testRequestKeyframeUsesTypedExactControlRecord() throws {
        let transport = FakeResponderOwnerTransport(autoCompleteSends: true)
        let context = wireContext(owner: 6, wire: 60, session: 41)
        transport.liveOwners[context.owner] = context.wireGeneration
        let adapter = MacPrivateResponderOwnerTransportAdapter(
            transport: transport,
            context: context
        )
        bindTestFrameSealer(adapter)

        let completed = generationResult { adapter.requestKeyframe(completion: $0) }
        XCTAssertNoThrow(try completed.result.get())
        XCTAssertEqual(transport.sends.count, 1)
        let frame = try XCTUnwrap(try FrameDecoder().push(
            transport.sends[0].data
        ).first)
        XCTAssertEqual(frame.channel, Channel.control.rawValue)
        XCTAssertEqual(frame.flags, 0)
        XCTAssertEqual(frame.payload, Data(#"{"type":"request_keyframe"}"#.utf8))
    }

    func testHeartbeatPongUsesCanonicalPayloadAndExactOwner() throws {
        let transport = FakeResponderOwnerTransport(autoCompleteSends: true)
        let context = wireContext(owner: 6, wire: 60, session: 41)
        transport.liveOwners[context.owner] = context.wireGeneration
        let adapter = MacPrivateResponderOwnerTransportAdapter(
            transport: transport,
            context: context
        )
        bindTestFrameSealer(adapter)

        var result: Result<Void, MacPrivateResponderPlatformError>?
        adapter.sendPong(sequence: 7, t0: 123) { result = $0 }
        let sentResult = try XCTUnwrap(result)
        XCTAssertNoThrow(try sentResult.get())
        XCTAssertEqual(transport.sends.map(\.owner), [context.owner])
        let frame = try XCTUnwrap(try FrameDecoder().push(
            transport.sends[0].data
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
    }

    func testInputAndResetUseAuthenticatedOwnerScopedRecords() throws {
        let transport = FakeResponderOwnerTransport(autoCompleteSends: true)
        let context = wireContext(owner: 6, wire: 60, session: 41)
        transport.liveOwners[context.owner] = context.wireGeneration
        let adapter = MacPrivateResponderOwnerTransportAdapter(
            transport: transport,
            context: context
        )
        bindTestFrameSealer(adapter)
        let event = InputEvent(
            type: InputType.touchMove.rawValue,
            tool: InputTool.mouse.rawValue,
            buttons: InputButtons.primary.rawValue,
            timestampMs: 17,
            x: 0.25,
            y: 0.75,
            pointerId: 1
        )

        var inputResult: Result<Void, MacPrivateResponderPlatformError>?
        adapter.sendInput(event) { inputResult = $0 }
        XCTAssertNoThrow(try XCTUnwrap(inputResult).get())
        let inputFrame = try XCTUnwrap(try FrameDecoder().push(
            transport.sends[0].data
        ).first)
        XCTAssertEqual(inputFrame.channel, Channel.input.rawValue)
        XCTAssertEqual(inputFrame.flags, 0)
        XCTAssertEqual(inputFrame.payload, InputCodec.encode(event))

        var resetResult: Result<Void, MacPrivateResponderPlatformError>?
        adapter.sendInputReset(reason: "focus_lost") { resetResult = $0 }
        XCTAssertNoThrow(try XCTUnwrap(resetResult).get())
        let resetFrame = try XCTUnwrap(try FrameDecoder().push(
            transport.sends[1].data
        ).first)
        XCTAssertEqual(resetFrame.channel, Channel.control.rawValue)
        XCTAssertEqual(resetFrame.flags, 0)
        XCTAssertEqual(
            resetFrame.payload,
            try XCTUnwrap(InputResetControl(reason: "focus_lost")?.wirePayload)
        )
        XCTAssertEqual(transport.sends.map(\.owner), [context.owner, context.owner])
    }

    func testByeUsesCanonicalSessionControlPayloadAndRealWriteCompletion() throws {
        let transport = FakeResponderOwnerTransport(autoCompleteSends: true)
        let context = wireContext(owner: 6, wire: 60, session: 41)
        transport.liveOwners[context.owner] = context.wireGeneration
        let adapter = MacPrivateResponderOwnerTransportAdapter(
            transport: transport,
            context: context
        )
        bindTestFrameSealer(adapter)

        var result: Result<Void, MacPrivateResponderPlatformError>?
        adapter.sendBye { result = $0 }

        XCTAssertNoThrow(try XCTUnwrap(result).get())
        let frame = try XCTUnwrap(try FrameDecoder().push(transport.sends[0].data).first)
        XCTAssertEqual(frame.channel, Channel.control.rawValue)
        XCTAssertEqual(frame.flags, 0)
        XCTAssertEqual(frame.payload, try XCTUnwrap(SessionControlWire.bye.wirePayload))
    }

    func testStaleSessionDoesNotSendAndMatchingCloseReleasesExactOwnerOnce() throws {
        let transport = FakeResponderOwnerTransport(autoCompleteSends: true)
        let context = wireContext(owner: 12, wire: 120, session: 41)
        transport.liveOwners[context.owner] = context.wireGeneration
        let adapter = MacPrivateResponderOwnerTransportAdapter(
            transport: transport,
            context: context
        )
        let stale = MacPrivateResponderHelloAck(
            generation: PortableSessionGeneration(rawValue: 42)!,
            identity: "mac",
            mediaRole: .receiver,
            authVersion: nil,
            challenge: nil,
            enrollment: false,
            localEnrollmentPublicKey: nil
        )

        let failed = generationResult { adapter.sendHelloAck(stale, completion: $0) }
        XCTAssertEqual(platformCode(failed.result), "stale_session_generation")
        XCTAssertTrue(transport.sends.isEmpty)

        adapter.close(generation: PortableSessionGeneration(rawValue: 42)!)
        XCTAssertTrue(transport.releases.isEmpty)
        adapter.close(generation: context.sessionGeneration)
        adapter.close(generation: context.sessionGeneration)
        XCTAssertEqual(transport.releases, [context.owner])
    }

    func testRealRuntimeKeepsOwnerPendingSendsRoundTripAndClosesOnlyThatOwner() throws {
        var events = [MacReceiverTransportEvent]()
        var sockets: FakeReceiverTransportSocketDriver?
        var timers: FakeReceiverTransportTimerDriver?
        let runtime = try MacReceiverTransportRuntime(
            configuration: .init(
                wired: .init(port: 0, networkScope: .allInterfaces),
                wireless: nil,
                maximumPendingClients: 2
            ),
            callbacks: .init(onEvent: { events.append($0) }),
            socketDriverFactory: { queue in
                let driver = FakeReceiverTransportSocketDriver(queue: queue)
                sockets = driver
                return driver
            },
            timerDriverFactory: { queue in
                let driver = FakeReceiverTransportTimerDriver(queue: queue)
                timers = driver
                return driver
            }
        )
        _ = timers
        runtime.start()
        runtime.waitUntilIdleForTesting()
        let socketDriver = try XCTUnwrap(sockets)
        socketDriver.reportListenerReady(route: .wired)
        runtime.waitUntilIdleForTesting()
        let socket = socketDriver.accept(route: .wired)
        runtime.waitUntilIdleForTesting()
        let owner = try XCTUnwrap(events.compactMap { event -> MacReceiverTransportOwnerID? in
            guard case .pendingClientAccepted(let value, _) = event else { return nil }
            return value
        }.first)
        let snapshot = runtimeSnapshot(runtime)
        let wire = try XCTUnwrap(snapshot.wireGenerations[owner])
        let context = MacPrivateSessionControlWireContext(
            owner: owner,
            wireGeneration: wire,
            sessionGeneration: PortableSessionGeneration(rawValue: 41)!
        )
        let adapter = MacPrivateResponderOwnerTransportAdapter(runtime: runtime, context: context)
        bindTestFrameSealer(adapter)
        let operation = operationContext(session: 41, operation: 1)

        var ordering = [String]()
        var openCompletion: MacPrivateResponderOperationCompletion<Void>?
        runtime.enqueue { _ in
            adapter.open(context: operation) {
                openCompletion = $0
                ordering.append("open-completed")
            }
            ordering.append("first-receive-can-run")
        }
        runtime.waitUntilIdleForTesting()
        XCTAssertEqual(ordering, ["open-completed", "first-receive-can-run"])
        XCTAssertNoThrow(try XCTUnwrap(openCompletion).result.get())
        XCTAssertEqual(runtimeSnapshot(runtime).clients[owner], .pending)
        let message = MacPrivateResponderFinalHelloAck(
            context: operation,
            identity: "mac-sink",
            mediaRole: .receiver
        )
        XCTAssertNoThrow(try operationResult {
            adapter.submitFinalHelloAck(message, completion: $0)
        }.result.get())
        runtime.waitUntilIdleForTesting()
        let frame = try XCTUnwrap(try FrameDecoder().push(try XCTUnwrap(socket.sent.first)).first)
        XCTAssertEqual(frame.channel, Channel.control.rawValue)

        adapter.close(generation: context.sessionGeneration)
        runtime.waitUntilIdleForTesting()
        XCTAssertTrue(runtimeSnapshot(runtime).clients.isEmpty)
        XCTAssertEqual(socket.closeCount, 1)
    }

    private func wireContext(owner: UInt64, wire: UInt64, session: UInt64)
        -> MacPrivateSessionControlWireContext {
        .init(
            owner: MacReceiverTransportOwnerID(rawValue: owner)!,
            wireGeneration: MacReceiverWireGeneration(rawValue: wire)!,
            sessionGeneration: PortableSessionGeneration(rawValue: session)!
        )
    }

    private func bindTestFrameSealer(_ adapter: MacPrivateResponderOwnerTransportAdapter) {
        adapter.bindSecureFrameSealer { channel, flags, payload in
            .success(FrameCodec.encode(channel: channel, flags: flags, payload: payload))
        }
    }

    private func operationContext(session: UInt64, operation: UInt64)
        -> MacPrivateResponderOperationContext {
        .init(
            generation: PortableSessionGeneration(rawValue: session)!,
            operation: PortableSessionOperationID(rawValue: operation)!
        )
    }

    private func operationResult(
        _ body: (@escaping (MacPrivateResponderOperationCompletion<Void>) -> Void) -> Void
    ) -> MacPrivateResponderOperationCompletion<Void> {
        let done = expectation(description: "operation completion")
        var result: MacPrivateResponderOperationCompletion<Void>?
        body { result = $0; done.fulfill() }
        wait(for: [done], timeout: 2)
        return try! XCTUnwrap(result)
    }

    private func generationResult(
        _ body: (@escaping (MacPrivateResponderGenerationCompletion<Void>) -> Void) -> Void
    ) -> MacPrivateResponderGenerationCompletion<Void> {
        let done = expectation(description: "generation completion")
        var result: MacPrivateResponderGenerationCompletion<Void>?
        body { result = $0; done.fulfill() }
        wait(for: [done], timeout: 2)
        return try! XCTUnwrap(result)
    }

    private func platformCode<Value>(
        _ result: Result<Value, MacPrivateResponderPlatformError>
    ) -> String? {
        guard case .failure(let error) = result else { return nil }
        return error.code
    }

    private func runtimeSnapshot(
        _ runtime: MacReceiverTransportRuntime
    ) -> MacReceiverTransportSnapshot {
        let done = expectation(description: "snapshot")
        var result: MacReceiverTransportSnapshot?
        runtime.snapshot { result = $0; done.fulfill() }
        wait(for: [done], timeout: 2)
        return try! XCTUnwrap(result)
    }
}

private final class FakeResponderOwnerTransport: MacPrivateResponderOwnerTransportSending {
    struct Send {
        let data: Data
        let owner: MacReceiverTransportOwnerID
        let completion: (MacReceiverTransportOwnerID, MacReceiverTransportSendResult) -> Void
    }

    var liveOwners = [MacReceiverTransportOwnerID: MacReceiverWireGeneration]()
    var failedClosed = false
    var sends = [Send]()
    var releases = [MacReceiverTransportOwnerID]()
    let autoCompleteSends: Bool

    init(autoCompleteSends: Bool = false) { self.autoCompleteSends = autoCompleteSends }

    func inspect(
        owner: MacReceiverTransportOwnerID,
        wireGeneration: MacReceiverWireGeneration,
        completion: @escaping (MacPrivateResponderOwnerTransportInspection) -> Void
    ) {
        if failedClosed { completion(.failedClosed); return }
        guard let live = liveOwners[owner] else { completion(.ownerUnavailable); return }
        completion(live == wireGeneration ? .available : .staleWireGeneration)
    }

    func send(
        _ data: Data,
        to owner: MacReceiverTransportOwnerID,
        completion: @escaping (MacReceiverTransportOwnerID, MacReceiverTransportSendResult) -> Void
    ) {
        sends.append(.init(data: data, owner: owner, completion: completion))
        if autoCompleteSends { completion(owner, .sent) }
    }

    func release(
        owner: MacReceiverTransportOwnerID,
        completion: ((MacReceiverTransportCommandResult) -> Void)?
    ) {
        releases.append(owner)
        liveOwners[owner] = nil
        completion?(.applied)
    }
}
