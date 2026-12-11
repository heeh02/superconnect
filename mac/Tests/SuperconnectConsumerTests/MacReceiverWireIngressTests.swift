import XCTest
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

final class MacReceiverWireIngressTests: XCTestCase {
    private final class Observations {
        var events: [MacReceiverTransportEvent] = []
        var frames: [(MacReceiverTransportOwnerID, MacReceiverWireFrame)] = []
    }

    private struct Harness {
        let runtime: MacReceiverTransportRuntime
        let sockets: FakeReceiverTransportSocketDriver
        let observations: Observations
    }

    func testOneByteFragmentationEmitsOneOwnerTaggedControlFrame() throws {
        let harness = try makeHarness(maxPending: 1)
        let (socket, owner) = accept(harness)
        let encoded = FrameCodec.encode(channel: .control, payload: Data([0x7b, 0x7d]))

        for byte in encoded { socket.reportReceived(Data([byte])) }
        harness.runtime.waitUntilIdleForTesting()

        XCTAssertEqual(harness.observations.frames.count, 1)
        XCTAssertEqual(harness.observations.frames[0].0, owner)
        XCTAssertEqual(
            harness.observations.frames[0].1,
            .control(flags: 0, payload: Data([0x7b, 0x7d]))
        )
        XCTAssertEqual(socket.closeCount, 0)
    }

    func testCoalescingDistinguishesControlInputAndValidatedVideo() throws {
        let harness = try makeHarness(maxPending: 1)
        let (socket, owner) = accept(harness)
        let fields = validFields(sourceFrameID: 71, epoch: 9001)
        let accessUnit = Data([0, 0, 0, 1, 0x26, 0xaa])
        let bytes = FrameCodec.encode(channel: .control, payload: Data([1]))
            + FrameCodec.encode(channel: .input, payload: Data([2, 3]))
            + FrameCodec.encode(
                channel: .video,
                flags: .keyframe,
                payload: VideoFrameMeta.encode(fields, wireVersion: VideoFrameMeta.latestVersion)
                    + accessUnit
            )

        socket.reportReceived(bytes)
        harness.runtime.waitUntilIdleForTesting()

        XCTAssertEqual(harness.observations.frames.map(\.0), [owner, owner, owner])
        XCTAssertEqual(harness.observations.frames.map(\.1), [
            .control(flags: 0, payload: Data([1])),
            .input(flags: 0, payload: Data([2, 3])),
            .video(flags: FrameFlags.keyframe.rawValue, meta: fields, accessUnit: accessUnit),
        ])
    }

    func testLegacyV1VideoMetaPreservesZeroEpochForSessionScopedMediaOwner() throws {
        let harness = try makeHarness(maxPending: 1)
        let (socket, owner) = accept(harness)
        let fields = validFields(sourceFrameID: 72, epoch: 0)
        let accessUnit = Data([0, 0, 0, 1, 0x65, 0xbb])

        socket.reportReceived(FrameCodec.encode(
            channel: .video,
            flags: .keyframe,
            payload: VideoFrameMeta.encode(fields, wireVersion: VideoFrameMeta.version)
                + accessUnit
        ))
        harness.runtime.waitUntilIdleForTesting()

        XCTAssertEqual(socket.closeCount, 0)
        XCTAssertEqual(harness.observations.frames.count, 1)
        let observed = try XCTUnwrap(harness.observations.frames.first)
        XCTAssertEqual(observed.0, owner)
        XCTAssertEqual(observed.1, .video(
            flags: FrameFlags.keyframe.rawValue,
            meta: fields,
            accessUnit: accessUnit
        ))
    }

    func testV2VideoMetaStillRejectsZeroEpoch() throws {
        let harness = try makeHarness(maxPending: 1)
        let (socket, owner) = accept(harness)
        let generation = try generation(for: owner, in: harness)
        let fields = validFields(sourceFrameID: 73, epoch: 0)

        socket.reportReceived(FrameCodec.encode(
            channel: .video,
            flags: .keyframe,
            payload: VideoFrameMeta.encode(fields, wireVersion: VideoFrameMeta.latestVersion)
                + Data([0, 0, 0, 1, 0x26, 0xcc])
        ))
        harness.runtime.waitUntilIdleForTesting()

        XCTAssertEqual(socket.closeCount, 1)
        XCTAssertTrue(harness.observations.events.contains(.wireIngressFailed(
            owner: owner,
            generation: generation,
            failure: .invalidVideoIdentity
        )))
    }

    func testOversizePoisonsOnlyOwnerThenReconnectGetsFreshGeneration() throws {
        let harness = try makeHarness(maxPending: 2)
        let (poisonedSocket, poisonedOwner) = accept(harness)
        let poisonedGeneration = try generation(for: poisonedOwner, in: harness)
        let oversizedHeader = Data([Channel.control.rawValue, 0, 0x01, 0x00, 0x00, 0x01])

        poisonedSocket.reportReceived(oversizedHeader)
        harness.runtime.waitUntilIdleForTesting()

        XCTAssertEqual(poisonedSocket.closeCount, 1)
        XCTAssertTrue(harness.observations.events.contains(
            .wireIngressFailed(
                owner: poisonedOwner,
                generation: poisonedGeneration,
                failure: .framePayloadTooLarge(FrameCodec.maxPayload + 1)
            )
        ))
        XCTAssertTrue(harness.observations.events.contains(
            .wireIngressReleased(owner: poisonedOwner, generation: poisonedGeneration)
        ))

        let (freshSocket, freshOwner) = accept(harness)
        let freshGeneration = try generation(for: freshOwner, in: harness)
        XCTAssertNotEqual(freshGeneration, poisonedGeneration)
        freshSocket.reportReceived(FrameCodec.encode(channel: .control, payload: Data([0x44])))
        harness.runtime.waitUntilIdleForTesting()

        XCTAssertEqual(harness.observations.frames.last?.0, freshOwner)
        XCTAssertEqual(
            harness.observations.frames.last?.1,
            .control(flags: 0, payload: Data([0x44]))
        )
        XCTAssertEqual(freshSocket.closeCount, 0)
    }

    func testMalformedSMMagicClosesExactOwnerWithoutVideoCallback() throws {
        let harness = try makeHarness(maxPending: 1)
        let (socket, owner) = accept(harness)
        let generation = try generation(for: owner, in: harness)
        let malformed = FrameCodec.encode(
            channel: .video,
            payload: Data([VideoFrameMeta.magic0, VideoFrameMeta.magic1, 0x99, 0])
        )

        socket.reportReceived(malformed)
        harness.runtime.waitUntilIdleForTesting()

        XCTAssertTrue(harness.observations.frames.isEmpty)
        XCTAssertEqual(socket.closeCount, 1)
        XCTAssertTrue(harness.observations.events.contains(
            .wireIngressFailed(
                owner: owner,
                generation: generation,
                failure: .malformedVideoMetadata
            )
        ))
    }

    func testTwoPendingOwnersHaveIsolatedDecodersAndReleaseGenerations() throws {
        let harness = try makeHarness(maxPending: 2)
        let (badSocket, badOwner) = accept(harness)
        let (goodSocket, goodOwner) = accept(harness)
        let badGeneration = try generation(for: badOwner, in: harness)
        let goodGeneration = try generation(for: goodOwner, in: harness)

        badSocket.reportReceived(FrameCodec.encode(channel: 0xff, flags: 0, payload: Data()))
        goodSocket.reportReceived(FrameCodec.encode(channel: .input, payload: Data([8, 9])))
        harness.runtime.waitUntilIdleForTesting()

        XCTAssertEqual(badSocket.closeCount, 1)
        XCTAssertEqual(goodSocket.closeCount, 0)
        XCTAssertTrue(harness.observations.events.contains(
            .wireIngressFailed(
                owner: badOwner,
                generation: badGeneration,
                failure: .unsupportedChannel(0xff)
            )
        ))
        XCTAssertTrue(harness.observations.events.contains(
            .wireIngressReleased(owner: badOwner, generation: badGeneration)
        ))
        XCTAssertFalse(harness.observations.events.contains(
            .wireIngressReleased(owner: goodOwner, generation: goodGeneration)
        ))
        XCTAssertEqual(harness.observations.frames.last?.0, goodOwner)
        XCTAssertEqual(
            harness.observations.frames.last?.1,
            .input(flags: 0, payload: Data([8, 9]))
        )
        XCTAssertEqual(snapshot(harness.runtime).wireGenerations, [goodOwner: goodGeneration])
    }

    func testActiveAndPendingReleaseDestroyTheirExactDecoderGeneration() throws {
        let harness = try makeHarness(maxPending: 2)
        let (_, activeOwner) = accept(harness)
        let activeGeneration = try generation(for: activeOwner, in: harness)
        XCTAssertEqual(command { done in
            harness.runtime.authenticationCompleted(for: activeOwner, completion: done)
        }, .applied)
        XCTAssertEqual(command { done in
            harness.runtime.release(owner: activeOwner, completion: done)
        }, .applied)
        XCTAssertTrue(harness.observations.events.contains(
            .wireIngressReleased(owner: activeOwner, generation: activeGeneration)
        ))

        let (_, pendingOwner) = accept(harness)
        let pendingGeneration = try generation(for: pendingOwner, in: harness)
        XCTAssertEqual(command { done in
            harness.runtime.release(owner: pendingOwner, completion: done)
        }, .applied)
        XCTAssertTrue(harness.observations.events.contains(
            .wireIngressReleased(owner: pendingOwner, generation: pendingGeneration)
        ))
        XCTAssertTrue(snapshot(harness.runtime).wireGenerations.isEmpty)
    }

    private func makeHarness(maxPending: UInt32) throws -> Harness {
        let observations = Observations()
        var sockets: FakeReceiverTransportSocketDriver?
        let configuration = try MacReceiverTransportConfiguration(
            wired: .init(port: 0, networkScope: .allInterfaces),
            wireless: nil,
            maximumPendingClients: maxPending,
            retryDelaysMs: [5]
        )
        let runtime = try MacReceiverTransportRuntime(
            configuration: configuration,
            callbacks: .init(
                onEvent: { observations.events.append($0) },
                onWireFrame: { observations.frames.append(($0, $1)) }
            ),
            socketDriverFactory: { queue in
                let value = FakeReceiverTransportSocketDriver(queue: queue)
                sockets = value
                return value
            },
            timerDriverFactory: DispatchReceiverTransportTimerDriver.init(queue:)
        )
        runtime.start()
        runtime.waitUntilIdleForTesting()
        let driver = try XCTUnwrap(sockets)
        driver.reportListenerReady(route: .wired)
        runtime.waitUntilIdleForTesting()
        return Harness(runtime: runtime, sockets: driver, observations: observations)
    }

    private func accept(
        _ harness: Harness
    ) -> (FakeReceiverTransportSocket, MacReceiverTransportOwnerID) {
        let before = harness.observations.events.count
        let socket = harness.sockets.accept(route: .wired)
        harness.runtime.waitUntilIdleForTesting()
        let owners: [MacReceiverTransportOwnerID] = harness.observations.events
            .dropFirst(before).compactMap { event in
            guard case .pendingClientAccepted(let owner, _) = event else { return nil }
            return owner
        }
        let owner = owners.first!
        return (socket, owner)
    }

    private func generation(
        for owner: MacReceiverTransportOwnerID,
        in harness: Harness
    ) throws -> MacReceiverWireGeneration {
        try XCTUnwrap(harness.observations.events.compactMap { event in
            guard case .wireIngressOpened(let candidate, let generation) = event,
                  candidate == owner else { return nil }
            return generation
        }.last)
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

    private func snapshot(_ runtime: MacReceiverTransportRuntime) -> MacReceiverTransportSnapshot {
        let ready = expectation(description: "wire snapshot")
        var value: MacReceiverTransportSnapshot?
        runtime.snapshot { value = $0; ready.fulfill() }
        wait(for: [ready], timeout: 2)
        return try! XCTUnwrap(value)
    }

    private func command(
        _ body: (@escaping (MacReceiverTransportCommandResult) -> Void) -> Void
    ) -> MacReceiverTransportCommandResult {
        let ready = expectation(description: "wire command")
        var value: MacReceiverTransportCommandResult?
        body { value = $0; ready.fulfill() }
        wait(for: [ready], timeout: 2)
        return try! XCTUnwrap(value)
    }
}
