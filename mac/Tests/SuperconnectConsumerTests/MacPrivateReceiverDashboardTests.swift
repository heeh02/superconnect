import XCTest
import SuperconnectDesignSystem
@testable import SuperconnectPrivateReverseSink

@MainActor
final class MacPrivateReceiverDashboardTests: XCTestCase {
    func testEveryReceiverStageProjectsStableHonestCopyAndTone() {
        let expected: [(
            MacPrivateReceiverDashboardStage,
            String,
            MacPrivateReceiverDashboardTone,
            MacPrivateReceiverDashboardSurfaceMode
        )] = [
            (.idle, "接收服务尚未启动", .neutral, .waiting),
            (.listening, "等待连接", .success, .waiting),
            (.authenticating, "正在验证连接", .busy, .connecting),
            (.awaitingApproval, "等待本机批准", .waiting, .connecting),
            (.preparingMedia, "正在准备画面", .busy, .connecting),
            (.awaitingAnchor, "等待首个可靠画面", .waiting, .connecting),
            (.streaming, "正在协同投屏", .success, .active),
            (.recovering, "正在恢复画面", .waiting, .recovering),
            (.degraded, "投屏受限运行", .busy, .recovering),
            (.failed, "连接失败", .failure, .failure),
        ]

        for (stage, title, tone, surfaceMode) in expected {
            let projection = MacPrivateReceiverDashboardProjection(
                MacPrivateReceiverDashboardPresentation(snapshot: snapshot(stage))
            )
            XCTAssertEqual(projection.stageTitle, title)
            XCTAssertEqual(projection.tone, tone)
            XCTAssertEqual(projection.surface.mode, surfaceMode)
        }
    }

    func testUnavailableEvidenceNeverBecomesSyntheticZeroOrPresentedProof() {
        let projection = MacPrivateReceiverDashboardProjection(
            MacPrivateReceiverDashboardPresentation(snapshot: snapshot(.awaitingAnchor))
        )

        XCTAssertEqual(projection.connectionRows.map(\.value), Array(repeating: "未提供", count: 5))
        XCTAssertEqual(projection.progressRows.map(\.value), Array(repeating: "未提供", count: 5))
        XCTAssertEqual(projection.progressRows.last?.label, "屏幕呈现")
        XCTAssertEqual(projection.progressRows.last?.value, "未提供")
        XCTAssertEqual(projection.connectionSection.availability, .unavailable)
        XCTAssertEqual(projection.connectionSection.observedRows, [])
        XCTAssertEqual(projection.connectionSection.unavailableCount, 5)
        XCTAssertEqual(projection.connectionSection.emptyTitle, "尚无设备信息")
        XCTAssertEqual(projection.progressSection.availability, .unavailable)
        XCTAssertEqual(projection.progressSection.observedRows, [])
        XCTAssertEqual(projection.progressSection.unavailableCount, 5)
        XCTAssertEqual(projection.progressSection.emptyTitle, "尚无可验证进度")
        XCTAssertEqual(projection.surface.mode, .connecting)
    }

    func testObservedZeroAndCountsRemainExactWhilePresentedCanStayUnavailable() {
        let presentation = MacPrivateReceiverDashboardPresentation(
            snapshot: snapshot(.streaming),
            connection: MacPrivateReceiverConnectionPresentation(
                deviceName: "MatePad Pro",
                peerAddress: "192.168.3.8:45831",
                transport: "无线",
                sessionGeneration: 12,
                streamEpoch: 44
            ),
            progress: MacPrivateReceiverProgressPresentation(
                receiverComplete: .observed(101),
                decoderSubmitted: .observed(100),
                decoderOutput: .observed(99),
                renderCalled: .observed(98),
                presented: .unavailable
            )
        )
        let projection = MacPrivateReceiverDashboardProjection(presentation)

        XCTAssertEqual(projection.connectionRows.map(\.value), [
            "MatePad Pro", "192.168.3.8:45831", "无线", "12", "44",
        ])
        XCTAssertEqual(projection.progressRows.map(\.value), ["101", "100", "99", "98", "未提供"])
        XCTAssertFalse(projection.hasPresentedEvidence)
        XCTAssertEqual(MacPrivateReceiverEvidenceCount.observed(0).displayText, "0")
        XCTAssertEqual(projection.connectionSection.availability, .complete)
        XCTAssertEqual(projection.connectionSection.observedRows.count, 5)
        XCTAssertEqual(projection.progressSection.availability, .partial)
        XCTAssertEqual(projection.progressSection.observedRows.map(\.value), ["101", "100", "99", "98"])
        XCTAssertEqual(projection.progressSection.unavailableCount, 1)
        XCTAssertEqual(projection.surface.mode, .active)
    }

    func testFailedStagePreservesRuntimeDetailAndOffersBoundedRecoveryCopy() {
        let projection = MacPrivateReceiverDashboardProjection(
            MacPrivateReceiverDashboardPresentation(
                snapshot: snapshot(.failed),
                detail: "配对凭据已失效。"
            )
        )

        XCTAssertEqual(projection.stageTitle, "连接失败")
        XCTAssertEqual(projection.stageDetail, "配对凭据已失效。")
        XCTAssertEqual(projection.surface.mode, .failure)
        XCTAssertEqual(projection.surface.title, "未能建立协同连接")
        XCTAssertEqual(projection.surface.detail, "配对凭据已失效。")
        XCTAssertEqual(projection.surface.guidance, "请返回发起端查看提示后重试；若问题持续，请检查网络与配对状态。")
    }

    func testLayoutPolicyUsesComfortableSplitAndScrollableNarrowFallback() {
        let desktop = MacPrivateReceiverDashboardLayoutPolicy.plan(forWidth: 1_200, height: 720)
        XCTAssertEqual(desktop.mode, .split)
        XCTAssertEqual(desktop.detailWidth, 344)
        XCTAssertEqual(desktop.contentPadding, 24)
        XCTAssertEqual(desktop.videoAspectRatio, 1.6)
        XCTAssertEqual(desktop.maximumContentWidth, 1_280)

        let screenshot = MacPrivateReceiverDashboardLayoutPolicy.plan(forWidth: 900, height: 540)
        XCTAssertEqual(screenshot.mode, .split)
        XCTAssertEqual(screenshot.detailWidth, 300)
        XCTAssertEqual(screenshot.contentPadding, 20)
        XCTAssertTrue(screenshot.allowsVerticalScrolling)

        let narrow = MacPrivateReceiverDashboardLayoutPolicy.plan(forWidth: 799, height: 540)
        XCTAssertEqual(narrow.mode, .stacked)
        XCTAssertNil(narrow.detailWidth)
        XCTAssertEqual(narrow.contentPadding, 16)
        XCTAssertTrue(narrow.allowsVerticalScrolling)

        XCTAssertEqual(MacPrivateReceiverDashboardLayoutPolicy.mode(forWidth: 800), .split)
        XCTAssertEqual(MacPrivateReceiverDashboardLayoutPolicy.mode(forWidth: 799), .stacked)
        XCTAssertEqual(MacPrivateReceiverDashboardLayoutPolicy.minimumWidth, 520)
        XCTAssertEqual(MacPrivateReceiverDashboardLayoutPolicy.minimumHeight, 460)
    }

    func testLayoutUsesAdvertisedVideoGeometryAndFallsBackForInvalidValues() {
        let portrait = MacPrivateReceiverDashboardLayoutPolicy.plan(
            forWidth: 700,
            height: 700,
            videoWidth: 1_080,
            videoHeight: 1_920
        )
        XCTAssertEqual(portrait.videoAspectRatio, 1_080.0 / 1_920.0, accuracy: 0.000_001)

        let invalid = MacPrivateReceiverDashboardLayoutPolicy.plan(
            forWidth: 700,
            height: 700,
            videoWidth: 0,
            videoHeight: 1_920
        )
        XCTAssertEqual(invalid.videoAspectRatio, 1.6)
    }
}

@MainActor
private func snapshot(
    _ stage: MacPrivateReceiverDashboardStage
) -> MacPrivateReceiverPresentationSnapshot {
    let runtime = try! MacPrivateReceiverPresentationRuntime(inputReturnSupported: true)
    switch stage {
    case .idle:
        break
    case .listening:
        _ = runtime.apply(.listenerListening)
    case .authenticating:
        _ = runtime.apply(.admissionAccepted(generation: 1))
    case .awaitingApproval:
        _ = runtime.apply(.admissionAccepted(generation: 1))
        _ = runtime.apply(.admissionAwaitingApproval(generation: 1))
    case .preparingMedia:
        _ = runtime.apply(.admissionAccepted(generation: 1))
        _ = runtime.apply(.capabilityCommitted(generation: 1, projection: .extend))
    case .awaitingAnchor:
        _ = runtime.apply(.admissionAccepted(generation: 1))
        _ = runtime.apply(.mediaConfigured(generation: 1, width: 1_920, height: 1_080))
    case .streaming:
        _ = runtime.apply(.admissionAccepted(generation: 1))
        _ = runtime.apply(.mediaAnchorDecoded(generation: 1))
    case .recovering:
        _ = runtime.apply(.admissionAccepted(generation: 1))
        _ = runtime.apply(.mediaRecoveryStarted(generation: 1, reason: .decoderBacklog))
    case .degraded:
        _ = runtime.apply(.admissionAccepted(generation: 1))
        _ = runtime.apply(.mediaAnchorDecoded(generation: 1))
        _ = runtime.apply(.mediaDegraded(generation: 1, reason: .softwareVideoPath))
    case .failed:
        _ = runtime.apply(.admissionAccepted(generation: 1))
        _ = runtime.apply(.sessionFailed(generation: 1))
    }
    return runtime.snapshot
}
