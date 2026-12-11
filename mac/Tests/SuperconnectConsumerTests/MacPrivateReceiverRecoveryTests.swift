import AppKit
import Foundation
import XCTest
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

final class MacPrivateReceiverRecoveryTests: XCTestCase {
    @MainActor
    func testSynchronousFailureIsSingleFlightDropsDeltaAndRecoversOnExactIDR() throws {
        let h = try RecoveryServiceHarness()
        let owner = recoveryContext(owner: 1, wire: 11, session: 21)
        h.start(owner, active: true)
        h.sendVideo(owner, frame: 1, anchor: true)
        h.runtime(owner).nextResult = { identity in
            .inputFailure(identity, stage: .decodeSubmit, status: -1)
        }

        h.sendVideo(owner, frame: 2, anchor: false)
        XCTAssertEqual(h.connection.keyframeRequests.map(\.context), [owner])
        XCTAssertEqual(h.runtime(owner).resets, [101])
        XCTAssertEqual(h.runtime(owner).submissions.count, 2)

        h.sendVideo(owner, frame: 3, anchor: false)
        XCTAssertEqual(h.connection.keyframeRequests.count, 1, "P-frame must not flood feedback")
        XCTAssertEqual(h.runtime(owner).submissions.count, 2, "P-frame must drop before decoder")
        h.connection.completeKeyframeRequest(at: 0, with: .applied)
        h.sendVideo(owner, frame: 4, anchor: true)

        XCTAssertEqual(h.runtime(owner).submissions.last?.identity.generation, 101)
        XCTAssertTrue(h.connection.releases.isEmpty)
    }

    @MainActor
    func testSecondFailureBadIDRAndFeedbackFailureReleaseOnlyExactOwner() throws {
        let h = try RecoveryServiceHarness()
        let a = recoveryContext(owner: 2, wire: 22, session: 32)
        let b = recoveryContext(owner: 3, wire: 23, session: 33)
        h.start(a, active: true)
        h.start(b, active: false)
        h.sendVideo(a, frame: 1, anchor: true)
        h.sendVideo(b, frame: 1, anchor: true)

        h.runtime(b).nextResult = { .fatal($0) }
        h.sendVideo(b, frame: 2, anchor: false)
        XCTAssertEqual(h.connection.keyframeRequests.map(\.context), [b])
        h.runtime(b).nextResult = { identity in
            .invalid(identity, reason: .anchorMissingParameterSets)
        }
        h.sendVideo(b, frame: 3, anchor: true)
        XCTAssertEqual(h.connection.releases, [b], "bad recovery IDR must close B only")

        h.runtime(a).nextResult = { .fatal($0) }
        h.sendVideo(a, frame: 2, anchor: false)
        XCTAssertEqual(h.connection.keyframeRequests.map(\.context), [b, a])
        h.connection.completeKeyframeRequest(at: 1, with: .failedClosed)
        XCTAssertEqual(h.connection.releases, [b, a], "feedback failure must close exact owner")
    }

    @MainActor
    func testAsyncFatalRecoversNonDisplayedOwnerAndSecondFatalFailsClosed() throws {
        let h = try RecoveryServiceHarness()
        let displayed = recoveryContext(owner: 4, wire: 44, session: 54)
        let background = recoveryContext(owner: 5, wire: 45, session: 55)
        h.start(displayed, active: true)
        h.start(background, active: false)
        h.sendVideo(displayed, frame: 1, anchor: true)
        h.sendVideo(background, frame: 1, anchor: true)

        h.runtime(background).triggerFatal()
        XCTAssertEqual(h.connection.keyframeRequests.map(\.context), [background])
        XCTAssertEqual(h.runtime(background).resets, [102])
        XCTAssertTrue(h.connection.releases.isEmpty)

        h.runtime(background).triggerFatal()
        XCTAssertEqual(h.connection.keyframeRequests.count, 1)
        XCTAssertEqual(h.connection.releases, [background])
        XCTAssertFalse(h.connection.releases.contains(displayed))
    }

    @MainActor
    func testLateFeedbackAfterReconnectIsInert() throws {
        let h = try RecoveryServiceHarness()
        let old = recoveryContext(owner: 6, wire: 66, session: 76)
        h.start(old, active: true)
        h.sendVideo(old, frame: 1, anchor: true)
        h.runtime(old).nextResult = { .fatal($0) }
        h.sendVideo(old, frame: 2, anchor: false)
        XCTAssertEqual(h.connection.keyframeRequests.count, 1)

        h.connection.emit(.ownerReleased(old, .active))
        let reconnect = recoveryContext(owner: 6, wire: 67, session: 77)
        h.start(reconnect, active: true)
        h.connection.completeKeyframeRequest(at: 0, with: .failedClosed)

        XCTAssertFalse(h.connection.releases.contains(reconnect))
        XCTAssertEqual(h.service.presentation.connection.sessionGeneration, 77)
    }

    @MainActor
    func testResetFailureReleasesWithoutLeavingRequestInFlight() throws {
        let h = try RecoveryServiceHarness()
        let owner = recoveryContext(owner: 7, wire: 87, session: 97)
        h.start(owner, active: true)
        h.sendVideo(owner, frame: 1, anchor: true)
        h.runtime(owner).failReset = true
        h.runtime(owner).nextResult = { .fatal($0) }

        h.sendVideo(owner, frame: 2, anchor: false)

        XCTAssertTrue(h.connection.keyframeRequests.isEmpty)
        XCTAssertEqual(h.connection.releases, [owner])
    }
}

@MainActor
private final class RecoveryServiceHarness {
    let connection = RecoveryFakeConnection()
    let media = RecoveryFakeMediaFactory()
    let service: MacPrivateReceiverService

    init() throws {
        let connection = self.connection
        var clock: UInt64 = 1_000
        service = try MacPrivateReceiverService(
            firstDecoderGeneration: .init(rawValue: 100)!,
            videoView: ReceiverVideoView(frame: .zero),
            connectionFactory: .init { callbacks in
                connection.callbacks = callbacks
                return connection
            },
            mediaFactory: media.factory,
            nowUS: { clock += 10; return clock },
            callbackEnqueue: { operation in MainActor.assumeIsolated { operation() } }
        )
        _ = service.start()
    }

    func start(_ context: MacPrivateSessionControlWireContext, active: Bool) {
        connection.emit(.ownerOpened(context))
        if active { connection.emit(.ownerPhaseChanged(context, .active)) }
        connection.emit(.capabilityCommitted(context))
        connection.emit(.sessionReady(context))
        media.pendingContexts.append(context)
        connection.control(.init(context: context, flags: 0, payload: recoveryVideoConfig()))
    }

    func sendVideo(
        _ context: MacPrivateSessionControlWireContext,
        frame: UInt32,
        anchor: Bool
    ) {
        connection.admit(.init(context: context, frame: .video(
            flags: anchor ? FrameFlags.keyframe.rawValue : 0,
            meta: .init(
                isSynthetic: false,
                isKeyframe: anchor,
                sourceFrameID: frame,
                captureTimeMs: frame * 16,
                accessUnitSeq: frame,
                streamEpoch: 900 + context.owner.rawValue
            ),
            accessUnit: Data([0, 0, 0, 1, anchor ? 0x65 : 0x41])
        )))
    }

    func runtime(_ context: MacPrivateSessionControlWireContext) -> RecoveryFakeMediaRuntime {
        media.runtimes[context]!
    }
}

@MainActor
private final class RecoveryFakeConnection: MacPrivateReceiverConnectionDriving,
    @unchecked Sendable {
    struct KeyframeRequest {
        let context: MacPrivateSessionControlWireContext
        let completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    }

    var callbacks = MacPrivateReceiverConnectionCallbacks()
    private(set) var keyframeRequests = [KeyframeRequest]()
    private(set) var releases = [MacPrivateSessionControlWireContext]()

    func start() {}
    nonisolated func stop(completion: (() -> Void)?) { completion?() }
    func wirelessEndpointAvailable(_: PortableListenerEndpointGeneration) {}
    func wirelessEndpointChanged(_: PortableListenerEndpointGeneration) {}
    func wirelessEndpointUnavailable(_: PortableListenerEndpointGeneration) {}
    func streamingStarted(context _: MacPrivateSessionControlWireContext) {}

    func requestKeyframe(
        context: MacPrivateSessionControlWireContext,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    ) {
        keyframeRequests.append(.init(context: context, completion: completion))
    }

    func release(
        context: MacPrivateSessionControlWireContext,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    ) {
        releases.append(context)
        completion?(.applied)
    }

    func completeKeyframeRequest(
        at index: Int,
        with result: MacPrivateReceiverConnectionCommandResult
    ) {
        keyframeRequests[index].completion?(result)
    }

    func emit(_ event: MacPrivateReceiverConnectionEvent) { callbacks.onEvent(event) }
    func admit(_ frame: MacPrivateReceiverAdmittedFrame) { callbacks.onAdmittedFrame(frame) }
    func control(_ control: MacPrivateReceiverPostReadyControl) {
        callbacks.onPostReadyControl(control)
    }
}

@MainActor
private final class RecoveryFakeMediaFactory {
    private(set) var runtimes = [MacPrivateSessionControlWireContext: RecoveryFakeMediaRuntime]()

    var factory: MacPrivateReceiverMediaRuntimeFactory {
        .init { [unowned self] _, generation, startedAtUS in
            let runtime = RecoveryFakeMediaRuntime(generation: generation, startedAtUS: startedAtUS)
            // The owner context is assigned by the harness after factory creation order.
            let context = pendingContexts.removeFirst()
            runtimes[context] = runtime
            return runtime
        }
    }

    var pendingContexts = [MacPrivateSessionControlWireContext]()
}

@MainActor
private final class RecoveryFakeMediaRuntime: MacPrivateReceiverMediaRuntimeDriving {
    private(set) var generation: UInt64
    private(set) var submissions = [EncodedVideoAccessUnit]()
    private(set) var resets = [UInt64]()
    var nextResult: ((VideoAccessUnitIdentity) -> VideoDecoderSubmitResult)?
    var failReset = false
    private let progress: PortableReceiverProgressRuntime?
    private var observer: (@MainActor () -> Void)?
    private var now: UInt64

    init(generation: UInt64, startedAtUS: UInt64) {
        self.generation = generation
        now = startedAtUS
        progress = try? .init(generation: generation, startedAtUS: startedAtUS)
    }

    func submitFromMediaOwner(
        _ accessUnit: EncodedVideoAccessUnit,
        receiverCompletedAtUS: UInt64
    ) throws -> VideoDecoderSubmitResult {
        submissions.append(accessUnit)
        now = max(now + 1, receiverCompletedAtUS)
        if let nextResult {
            self.nextResult = nil
            let result = nextResult(accessUnit.identity)
            switch result {
            case .inputFailure, .fatal:
                now += 1
                _ = try? progress?.apply(.fatal(
                    generation: generation,
                    observedAtUS: now,
                    reason: .decoder
                ))
                observer?()
            default:
                break
            }
            return result
        }
        return .accepted(accessUnit.identity)
    }

    func resetFromMediaOwner(generation: UInt64, observedAtUS: UInt64) throws {
        if failReset { throw RecoveryFakeFailure.reset }
        _ = try progress?.apply(.reset(generation: generation, observedAtUS: observedAtUS))
        self.generation = generation
        resets.append(generation)
        now = max(now, observedAtUS)
    }

    func observeProgressFromMediaOwner(_ observer: @escaping @MainActor () -> Void) {
        self.observer = observer
    }

    func progressSnapshotFromMediaOwner(
        observedAtUS: UInt64
    ) throws -> PortableReceiverProgressSnapshot? {
        try progress?.snapshot(observedAtUS: observedAtUS)
    }

    func triggerFatal() {
        now += 1
        _ = try? progress?.apply(.fatal(
            generation: generation,
            observedAtUS: now,
            reason: .decoder
        ))
        observer?()
    }
}

private enum RecoveryFakeFailure: Error { case reset }

private func recoveryContext(
    owner: UInt64,
    wire: UInt64,
    session: UInt64
) -> MacPrivateSessionControlWireContext {
    .init(
        owner: .init(rawValue: owner)!,
        wireGeneration: .init(rawValue: wire)!,
        sessionGeneration: .init(rawValue: session)!
    )
}

private func recoveryVideoConfig() -> Data {
    Data(#"{"type":"video_config","width":1920,"height":1080,"codec":"h264","hdr":"off","lowLatency":false,"refreshRate":60}"#.utf8)
}
