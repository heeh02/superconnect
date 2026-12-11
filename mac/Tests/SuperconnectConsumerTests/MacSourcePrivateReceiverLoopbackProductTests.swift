import XCTest
@testable import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

final class MacSourcePrivateReceiverLoopbackProductTests: XCTestCase {
    @MainActor
    func testCanonicalSecureSourceToReceiverReachesReadyAndRoutesEncryptedVideo() async throws {
        try requireCore()
        let harness = try MacSourcePrivateReceiverLoopbackHarness()
        let source = try await harness.connectSource()
        XCTAssertEqual(source.sourceReady.current, 1)
        XCTAssertEqual(harness.readyCount(for: source.context), 1)

        source.sendVideoConfiguration(codec: "h264", lowLatency: false, refreshRate: 60)
        _ = try source.sendVideo(
            wireVersion: VideoFrameMeta.latestVersion,
            sourceFrameID: 11,
            captureTimeMs: 1_234,
            accessUnitSequence: 7,
            streamEpoch: 9_001,
            anchor: true,
            accessUnit: Data([0, 0, 0, 1, 0x26, 0xaa])
        )
        try await harness.eventually("encrypted video did not reach the receiver") {
            harness.media.submitCount(for: source.context) == 1
        }
        XCTAssertEqual(harness.media.submittedSourceFrameIDs(for: source.context), [11])
        let videoBytes = Data([0, 0, 0, 1, 0x26, 0xaa])
        XCTAssertFalse(harness.links[0].terminals.contains { terminal in
            terminal.direction == .sourceToReceiver
                && terminal.record.range(of: videoBytes) != nil
        })
    }

    @MainActor
    func testPlaintextAfterReadyFailsClosed() async throws {
        try requireCore()
        let harness = try MacSourcePrivateReceiverLoopbackHarness()
        let source = try await harness.connectSource()
        source.transport.send(FrameCodec.encode(
            channel: .control,
            payload: Data(#"{"type":"ping","seq":7,"t0":1}"#.utf8)
        ))
        try await harness.eventually("plaintext downgrade was accepted") {
            harness.releaseCount(for: source.context) == 1
        }
        XCTAssertEqual(harness.media.submitCount(for: source.context), 0)
        XCTAssertTrue(harness.journal.actions.contains { action in
            guard case .connection(.ownerFailed(
                let context,
                .wireIngress(.frameDecoderFailure)
            )) = action else { return false }
            return context == source.context
        })
    }

    @MainActor
    func testCoalescedEncryptedVideoFramesRouteOneAtATime() async throws {
        try requireCore()
        let harness = try MacSourcePrivateReceiverLoopbackHarness()
        let source = try await harness.connectSource()
        source.sendVideoConfiguration(codec: "h264", lowLatency: false, refreshRate: 60)
        harness.settle()
        let first = try source.sealedVideoFrame(
            wireVersion: VideoFrameMeta.latestVersion,
            sourceFrameID: 21,
            captureTimeMs: 2_001,
            accessUnitSequence: 21,
            streamEpoch: 9_021,
            anchor: true,
            accessUnit: Data([0, 0, 0, 1, 0x26, 0x21])
        )
        let second = try source.sealedVideoFrame(
            wireVersion: VideoFrameMeta.latestVersion,
            sourceFrameID: 22,
            captureTimeMs: 2_002,
            accessUnitSequence: 22,
            streamEpoch: 9_021,
            anchor: false,
            accessUnit: Data([0, 0, 0, 1, 0x02, 0x22])
        )

        source.injectFromSource(first + second)
        try await harness.eventually("coalesced encrypted frames did not drain in order") {
            harness.media.submitCount(for: source.context) == 2
        }
        XCTAssertEqual(
            harness.media.submittedSourceFrameIDs(for: source.context),
            [21, 22]
        )
    }

    @MainActor
    func testTamperAndReplayFailClosed() async throws {
        try requireCore()
        let tamperHarness = try MacSourcePrivateReceiverLoopbackHarness()
        let tamperSource = try await tamperHarness.connectSource()
        var tampered = try tamperSource.sealedVideoFrame(
            wireVersion: VideoFrameMeta.latestVersion,
            sourceFrameID: 12,
            captureTimeMs: 1_235,
            accessUnitSequence: 8,
            streamEpoch: 9_002,
            anchor: true,
            accessUnit: Data([0, 0, 0, 1, 0x26, 0xab])
        )
        tampered[tampered.index(before: tampered.endIndex)] ^= 0x80
        tamperSource.injectFromSource(tampered)
        try await tamperHarness.eventually("tampered record was accepted") {
            tamperHarness.releaseCount(for: tamperSource.context) == 1
        }

        let replayHarness = try MacSourcePrivateReceiverLoopbackHarness()
        let replaySource = try await replayHarness.connectSource()
        replaySource.sendVideoConfiguration(codec: "h264", lowLatency: false, refreshRate: 60)
        replayHarness.settle()
        let valid = try replaySource.sealedVideoFrame(
            wireVersion: VideoFrameMeta.latestVersion,
            sourceFrameID: 13,
            captureTimeMs: 1_236,
            accessUnitSequence: 9,
            streamEpoch: 9_003,
            anchor: true,
            accessUnit: Data([0, 0, 0, 1, 0x26, 0xac])
        )
        replaySource.injectFromSource(valid)
        try await replayHarness.eventually("first authenticated record did not route") {
            replayHarness.media.submitCount(for: replaySource.context) == 1
        }
        replaySource.injectFromSource(valid)
        try await replayHarness.eventually("replayed record was accepted") {
            replayHarness.releaseCount(for: replaySource.context) == 1
        }
    }

    private func requireCore() throws {
        guard Session.usesRustSessionLifecycle,
              PortableSessionRuntime.usesPortableCore,
              PortableCapabilityRuntime.usesPortableCore,
              PortableListenerLifecycleRuntime.usesPortableCore,
              PortableAdmissionRuntime.usesPortableCore else {
            throw XCTSkip("secure receiver loopback requires active Rust ABIs")
        }
    }
}
