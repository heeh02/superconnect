import Foundation

/// Read-only observation of the optional media route. These values are projections of the existing
/// typed router state; the UI never writes them back into media policy.
enum SessionOptionalRouteObservation: Equatable {
    case reliable
    case probing
    case awaitingReceiverOutput
    case auxiliaryActive
    case reliableFallback
}

enum CollaborationSessionPhase: Equatable {
    case idle
    case connecting
    case authenticating
    case preparingAnchor
    case playing
    case recovering
    case reliableFallback
    case receiverFeedbackStale
    case needsPermission
    case blocked
    case failed

    var title: String {
        switch self {
        case .idle: return "尚未连接"
        case .connecting: return "建立连接"
        case .authenticating: return "连接 / 认证"
        case .preparingAnchor: return "准备画面锚点"
        case .playing: return "播放已确认"
        case .recovering: return "恢复画面"
        case .reliableFallback: return "已切换可靠通道"
        case .receiverFeedbackStale: return "接收端反馈中断"
        case .needsPermission: return "等待权限"
        case .blocked: return "设备正被占用"
        case .failed: return "会话中断"
        }
    }
}

enum CollaborationBottleneck: Equatable {
    case sessionSetup
    case waitingForReceiverEvidence
    case staleReceiverEvidence
    case anchor
    case decoderAdmission
    case decoderOutput
    case renderSubmission
    case presentationEvidence

    var title: String {
        switch self {
        case .sessionSetup: return "会话尚未进入画面链路"
        case .waitingForReceiverEvidence: return "等待接收端证据"
        case .staleReceiverEvidence: return "接收端证据已过期"
        case .anchor: return "等待可解码锚点"
        case .decoderAdmission: return "解码提交阶段落后"
        case .decoderOutput: return "硬件解码输出阶段落后"
        case .renderSubmission: return "渲染调用阶段落后"
        case .presentationEvidence: return "呈现证据未接入"
        }
    }
}

enum CollaborationSessionStage: CaseIterable, Equatable {
    case connection
    case authentication
    case anchor
    case receiverComplete
    case decoderSubmitted
    case decoderOutput
    case renderCalled
    case presented

    var title: String {
        switch self {
        case .connection: return "连接"
        case .authentication: return "认证"
        case .anchor: return "准备锚点"
        case .receiverComplete: return "接收完整"
        case .decoderSubmitted: return "解码提交"
        case .decoderOutput: return "解码输出"
        case .renderCalled: return "渲染调用"
        case .presented: return "屏幕呈现"
        }
    }
}

struct CollaborationStagePresentation: Equatable {
    let stage: CollaborationSessionStage
    let value: String
    let confirmed: Bool
}

/// Pure GUI projection. It consumes facts but owns no timer, transport, session or media action.
struct CollaborationSessionInspectorViewModel: Equatable {
    let phase: CollaborationSessionPhase
    let summary: String
    let bottleneck: CollaborationBottleneck
    let stages: [CollaborationStagePresentation]

    init(connection: ConnectionState, telemetry: SessionTelemetry?) {
        let facts = telemetry ?? SessionTelemetry()
        let remoteObserved = facts.receiverSessionGeneration != 0
        phase = Self.phase(connection: connection, facts: facts, remoteObserved: remoteObserved)
        summary = Self.summary(phase: phase, facts: facts)
        bottleneck = Self.bottleneck(
            connection: connection, facts: facts, remoteObserved: remoteObserved)
        stages = CollaborationSessionStage.allCases.map {
            Self.stage($0, connection: connection, facts: facts, remoteObserved: remoteObserved)
        }
    }

    func stage(_ stage: CollaborationSessionStage) -> CollaborationStagePresentation {
        stages.first { $0.stage == stage }
            ?? CollaborationStagePresentation(stage: stage, value: "—", confirmed: false)
    }

    var snapshotLines: [String] {
        ["phase=\(phase.title)", "summary=\(summary)", "bottleneck=\(bottleneck.title)"]
            + stages.map { "\($0.stage.title)=\($0.value)" }
    }
}

private extension CollaborationSessionInspectorViewModel {
    static func phase(
        connection: ConnectionState,
        facts: SessionTelemetry,
        remoteObserved: Bool
    ) -> CollaborationSessionPhase {
        switch connection {
        case .idle: return .idle
        case .needsPermission: return .needsPermission
        case .blocked: return .blocked
        case .failed: return .failed
        case .waitingForDevice: return .connecting
        case .connecting:
            return facts.sessionAttemptStarted ? .authenticating : .connecting
        case .connected:
            if facts.receiverProgressFreshness == .stale { return .receiverFeedbackStale }
            if facts.optionalRoute == .reliableFallback { return .reliableFallback }
            if facts.receiverAwaitingKeyframe
                || (facts.optionalRoute == .awaitingReceiverOutput && remoteObserved) {
                return .recovering
            }
            if remoteObserved && facts.renderCalled > 0 { return .playing }
            return facts.sessionAuthenticated ? .preparingAnchor : .authenticating
        }
    }

    static func summary(phase: CollaborationSessionPhase, facts: SessionTelemetry) -> String {
        switch phase {
        case .idle: return "选择连接后，此处会按真实证据显示协同链路"
        case .connecting: return "正在寻找并建立设备连接"
        case .authenticating: return "正在建立可信会话，尚未确认远端画面"
        case .preparingAnchor:
            return facts.senderProducing
                ? "本地发送已开始，等待接收端证据"
                : "可信会话已建立，正在准备首个画面锚点"
        case .playing: return "接收端已报告渲染调用；屏幕扫描呈现仍待证据"
        case .recovering: return "接收端正在等待可解码锚点"
        case .reliableFallback: return "可选低延迟链路不可用，画面继续走可靠通道"
        case .receiverFeedbackStale: return "已保留最后计数，但不再据此确认远端播放"
        case .needsPermission: return "完成系统权限后才能建立协同会话"
        case .blocked: return "同一设备已有其他活动会话"
        case .failed: return "连接未能继续，可按上方提示重试"
        }
    }

    static func bottleneck(
        connection: ConnectionState,
        facts: SessionTelemetry,
        remoteObserved: Bool
    ) -> CollaborationBottleneck {
        guard connection.isConnected else { return .sessionSetup }
        if facts.receiverProgressFreshness == .stale { return .staleReceiverEvidence }
        guard remoteObserved else { return .waitingForReceiverEvidence }
        if facts.receiverAwaitingKeyframe { return .anchor }
        if lags(upstream: facts.receiverCompleteFPS, downstream: facts.decoderSubmitFPS) {
            return .decoderAdmission
        }
        if lags(upstream: facts.decoderSubmitFPS, downstream: facts.decoderOutputFPS) {
            return .decoderOutput
        }
        if lags(upstream: facts.decoderOutputFPS, downstream: facts.renderCalledFPS) {
            return .renderSubmission
        }
        if facts.receiverComplete > 0 && facts.decoderSubmitted == 0 { return .decoderAdmission }
        if facts.decoderSubmitted > 0 && facts.decoderOutput == 0 { return .decoderOutput }
        if facts.decoderOutput > 0 && facts.renderCalled == 0 { return .renderSubmission }
        return .presentationEvidence
    }

    static func lags(upstream: Int, downstream: Int) -> Bool {
        guard upstream >= 5 else { return false }
        return upstream - downstream >= max(3, upstream / 5)
    }

    static func stage(
        _ stage: CollaborationSessionStage,
        connection: ConnectionState,
        facts: SessionTelemetry,
        remoteObserved: Bool
    ) -> CollaborationStagePresentation {
        let stale = facts.receiverProgressFreshness == .stale
        switch stage {
        case .connection:
            let complete = connection.isConnected
            return .init(stage: stage, value: complete ? "已完成" : connectionValue(connection), confirmed: complete)
        case .authentication:
            return .init(stage: stage, value: facts.sessionAuthenticated ? "已完成" : "等待确认",
                         confirmed: facts.sessionAuthenticated)
        case .anchor:
            if stale { return .init(stage: stage, value: "证据已过期", confirmed: false) }
            if facts.receiverAwaitingKeyframe {
                return .init(stage: stage, value: "等待锚点", confirmed: false)
            }
            let output = facts.lastDecoderOutputFrameId != 0
            return .init(stage: stage, value: output ? "已输出" : "等待证据", confirmed: output)
        case .receiverComplete:
            return remoteStage(
                stage, facts.receiverComplete, facts.receiverCompleteFPS, remoteObserved, stale)
        case .decoderSubmitted:
            return remoteStage(
                stage, facts.decoderSubmitted, facts.decoderSubmitFPS, remoteObserved, stale)
        case .decoderOutput:
            return remoteStage(
                stage, facts.decoderOutput, facts.decoderOutputFPS, remoteObserved, stale)
        case .renderCalled:
            return remoteStage(
                stage, facts.renderCalled, facts.renderCalledFPS, remoteObserved, stale)
        case .presented:
            return .init(stage: stage, value: "未提供", confirmed: false)
        }
    }

    static func connectionValue(_ state: ConnectionState) -> String {
        switch state {
        case .idle: return "未连接"
        case .connecting: return "进行中"
        case .waitingForDevice: return "等待设备"
        case .needsPermission: return "等待权限"
        case .failed: return "失败"
        case .blocked: return "已占用"
        case .connected: return "已完成"
        }
    }

    static func remoteStage(
        _ stage: CollaborationSessionStage,
        _ count: UInt64,
        _ rate: Int,
        _ observed: Bool,
        _ stale: Bool
    ) -> CollaborationStagePresentation {
        guard observed else { return .init(stage: stage, value: "等待证据", confirmed: false) }
        let value = rate > 0 ? "\(count) · \(rate) fps" : "\(count)"
        return .init(
            stage: stage, value: stale ? "过期 · \(value)" : value,
            confirmed: !stale && count > 0)
    }
}
