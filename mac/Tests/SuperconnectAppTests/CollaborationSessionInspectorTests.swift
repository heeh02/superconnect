import XCTest
import Combine
import SuperconnectCore
@testable import superconnect_app_standard

final class CollaborationSessionInspectorTests: XCTestCase {
    func testLocalSenderFactsNeverBecomeRemotePlaybackEvidence() {
        var telemetry = SessionTelemetry()
        telemetry.sessionAttemptStarted = true
        telemetry.sessionAuthenticated = true
        telemetry.senderProducing = true
        telemetry.fps = 60
        telemetry.localSendProcessP95Ms = 3.5

        let model = CollaborationSessionInspectorViewModel(
            connection: .connected, telemetry: telemetry)

        XCTAssertEqual(model.phase, .preparingAnchor)
        XCTAssertEqual(model.bottleneck, .waitingForReceiverEvidence)
        XCTAssertEqual(model.summary, "本地发送已开始，等待接收端证据")
        XCTAssertEqual(model.stage(.receiverComplete).value, "等待证据")
        XCTAssertEqual(model.stage(.presented).value, "未提供")
    }

    func testReceiverRatesIdentifyTheFirstLaggingRemoteBoundary() {
        var telemetry = remoteTelemetry()
        telemetry.receiverCompleteFPS = 60
        telemetry.decoderSubmitFPS = 41
        telemetry.decoderOutputFPS = 40
        telemetry.renderCalledFPS = 40

        let model = CollaborationSessionInspectorViewModel(
            connection: .connected, telemetry: telemetry)

        XCTAssertEqual(model.phase, .playing)
        XCTAssertEqual(model.bottleneck, .decoderAdmission)
        XCTAssertEqual(model.stage(.receiverComplete).value, "120 · 60 fps")
        XCTAssertEqual(model.stage(.decoderSubmitted).value, "102 · 41 fps")
    }

    func testAwaitingKeyframeAndFallbackRemainDistinctTypedPhases() {
        var recovering = remoteTelemetry()
        recovering.receiverAwaitingKeyframe = true
        recovering.optionalRoute = .awaitingReceiverOutput
        XCTAssertEqual(
            CollaborationSessionInspectorViewModel(
                connection: .connected, telemetry: recovering).phase,
            .recovering)

        recovering.optionalRoute = .reliableFallback
        XCTAssertEqual(
            CollaborationSessionInspectorViewModel(
                connection: .connected, telemetry: recovering).phase,
            .reliableFallback)
    }

    func testViewSnapshotNamesEvidenceWithoutClaimingPresentation() {
        let model = CollaborationSessionInspectorViewModel(
            connection: .connected, telemetry: remoteTelemetry())

        XCTAssertEqual(model.snapshotLines, [
            "phase=播放已确认",
            "summary=接收端已报告渲染调用；屏幕扫描呈现仍待证据",
            "bottleneck=呈现证据未接入",
            "连接=已完成",
            "认证=已完成",
            "准备锚点=已输出",
            "接收完整=120 · 58 fps",
            "解码提交=102 · 55 fps",
            "解码输出=100 · 54 fps",
            "渲染调用=99 · 54 fps",
            "屏幕呈现=未提供",
        ])
    }

    func testTelemetryObservationPublishesLifecycleFactsAndReset() throws {
        let runtime = HostTelemetryRuntime(frameLock: NSLock())
        var latest = SessionTelemetry()
        let cancellable = runtime.publisher.sink { latest = $0 }
        defer { cancellable.cancel() }

        runtime.begin(bitrateMbps: 50)
        runtime.markSessionAttemptStarted()
        runtime.markAuthenticated()
        runtime.markSenderProducing()
        runtime.setOptionalRoute(.awaitingReceiverOutput)

        XCTAssertTrue(latest.sessionAttemptStarted)
        XCTAssertTrue(latest.sessionAuthenticated)
        XCTAssertTrue(latest.senderProducing)
        XCTAssertEqual(latest.optionalRoute, .awaitingReceiverOutput)

        runtime.resetSessionObservation()
        XCTAssertFalse(latest.sessionAttemptStarted)
        XCTAssertFalse(latest.sessionAuthenticated)
        XCTAssertFalse(latest.senderProducing)
        XCTAssertEqual(latest.optionalRoute, .reliable)
        XCTAssertEqual(latest.receiverSessionGeneration, 0)
    }

    func testReceiverEvidenceExpiresAfterThreeMonotonicSecondsAndFreshReportRecovers() {
        let runtime = HostTelemetryRuntime(frameLock: NSLock())
        var latest = SessionTelemetry()
        let cancellable = runtime.publisher.sink { latest = $0 }
        defer { cancellable.cancel() }

        runtime.consumeReceiverProgress(progress(render: 1), now: 1_000_000_000)
        XCTAssertEqual(latest.receiverProgressFreshness, .fresh)

        runtime.refreshReceiverProgressFreshness(now: 3_999_999_999)
        XCTAssertEqual(latest.receiverProgressFreshness, .fresh)
        runtime.refreshReceiverProgressFreshness(now: 4_000_000_000)
        XCTAssertEqual(latest.receiverProgressFreshness, .stale)

        runtime.consumeReceiverProgress(progress(render: 2), now: 4_100_000_000)
        XCTAssertEqual(latest.receiverProgressFreshness, .fresh)
        runtime.resetSessionObservation()
        XCTAssertEqual(latest.receiverProgressFreshness, .unobserved)
    }

    func testStaleReceiverCountsCannotKeepPlaybackConfirmed() {
        var telemetry = remoteTelemetry()
        telemetry.receiverProgressFreshness = .stale

        let model = CollaborationSessionInspectorViewModel(
            connection: .connected, telemetry: telemetry)

        XCTAssertEqual(model.phase, .receiverFeedbackStale)
        XCTAssertEqual(model.bottleneck, .staleReceiverEvidence)
        XCTAssertEqual(model.stage(.renderCalled).value, "过期 · 99 · 54 fps")
        XCTAssertFalse(model.stage(.renderCalled).confirmed)
        XCTAssertEqual(model.stage(.anchor).value, "证据已过期")
    }

    private func remoteTelemetry() -> SessionTelemetry {
        var telemetry = SessionTelemetry()
        telemetry.sessionAttemptStarted = true
        telemetry.sessionAuthenticated = true
        telemetry.senderProducing = true
        telemetry.receiverSessionGeneration = 3
        telemetry.decoderGeneration = 4
        telemetry.receiverComplete = 120
        telemetry.decoderSubmitted = 102
        telemetry.decoderOutput = 100
        telemetry.renderCalled = 99
        telemetry.receiverCompleteFPS = 58
        telemetry.decoderSubmitFPS = 55
        telemetry.decoderOutputFPS = 54
        telemetry.renderCalledFPS = 54
        telemetry.lastDecoderOutputFrameId = 100
        telemetry.lastRenderCalledFrameId = 99
        return telemetry
    }

    private func progress(render: UInt64) -> ReceiverProgress {
        ReceiverProgress(
            sessionGeneration: 3,
            decoderGeneration: 4,
            receiverComplete: render,
            decoderSubmitted: render,
            decoderOutput: render,
            renderCalled: render,
            lastReceiverCompleteFrameId: UInt32(render),
            lastDecoderSubmittedFrameId: UInt32(render),
            lastDecoderOutputFrameId: UInt32(render),
            lastRenderCalledFrameId: UInt32(render),
            awaitingKeyframe: false)
    }
}
