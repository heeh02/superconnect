import Foundation

public enum MacPrivateReceiverDashboardEvidenceAvailability: Equatable, Sendable {
    case unavailable
    case partial
    case complete
}

public struct MacPrivateReceiverDashboardSectionProjection: Equatable, Sendable {
    public let title: String
    public let emptyTitle: String
    public let emptyDetail: String
    public let observedRows: [MacPrivateReceiverDashboardRow]
    public let unavailableCount: Int
    public let availability: MacPrivateReceiverDashboardEvidenceAvailability

    init(
        title: String,
        emptyTitle: String,
        emptyDetail: String,
        rows: [MacPrivateReceiverDashboardRow]
    ) {
        self.title = title
        self.emptyTitle = emptyTitle
        self.emptyDetail = emptyDetail
        observedRows = rows.filter(\.hasEvidence)
        unavailableCount = rows.count - observedRows.count
        if observedRows.isEmpty {
            availability = .unavailable
        } else if unavailableCount == 0 {
            availability = .complete
        } else {
            availability = .partial
        }
    }
}

public enum MacPrivateReceiverDashboardSurfaceMode: Equatable, Sendable {
    case waiting
    case connecting
    case active
    case recovering
    case failure
}

public struct MacPrivateReceiverDashboardSurfaceProjection: Equatable, Sendable {
    public let mode: MacPrivateReceiverDashboardSurfaceMode
    public let title: String
    public let detail: String
    public let guidance: String?
    public let icon: String
}

/// Pure projection kept separate from SwiftUI so copy and evidence honesty are unit-testable.
public struct MacPrivateReceiverDashboardProjection: Equatable, Sendable {
    public let stageTitle: String
    public let stageDetail: String
    public let stageIcon: String
    public let tone: MacPrivateReceiverDashboardTone
    public let connectionRows: [MacPrivateReceiverDashboardRow]
    public let progressRows: [MacPrivateReceiverDashboardRow]
    public let connectionSection: MacPrivateReceiverDashboardSectionProjection
    public let progressSection: MacPrivateReceiverDashboardSectionProjection
    public let surface: MacPrivateReceiverDashboardSurfaceProjection
    public let hasPresentedEvidence: Bool

    public init(_ presentation: MacPrivateReceiverDashboardPresentation) {
        let snapshot = presentation.snapshot
        let stage = Self.phaseProjection(snapshot.phase)
        let suppliedDetail = presentation.detail?.trimmingCharacters(in: .whitespacesAndNewlines)
        stageTitle = stage.title
        stageDetail = suppliedDetail.flatMap { $0.isEmpty ? nil : $0 }
            ?? Self.reasonDetail(snapshot)
            ?? stage.detail
        stageIcon = stage.icon
        tone = Self.dashboardTone(snapshot.tone)
        connectionRows = Self.connectionRows(presentation.connection)
        progressRows = Self.progressRows(presentation.progress)
        connectionSection = .init(
            title: "连接信息",
            emptyTitle: "尚无设备信息",
            emptyDetail: "建立连接后，这里会显示设备与传输信息。",
            rows: connectionRows
        )
        progressSection = .init(
            title: "画面管线",
            emptyTitle: "尚无可验证进度",
            emptyDetail: "收到画面后，这里会显示实际处理计数。",
            rows: progressRows
        )
        surface = Self.surfaceProjection(
            phase: snapshot.phase,
            detail: stageDetail,
            icon: stage.icon
        )
        hasPresentedEvidence = presentation.progress.presented.isObserved
    }
}

private extension MacPrivateReceiverEvidenceCount {
    var isObserved: Bool {
        if case .observed = self { return true }
        return false
    }
}

private extension MacPrivateReceiverDashboardProjection {
    typealias StageProjection = (
        title: String,
        detail: String,
        icon: String
    )

    static func phaseProjection(
        _ phase: MacPrivateReceiverPresentationPhase
    ) -> StageProjection {
        switch phase {
        case .idle:
            ("接收服务尚未启动", "启动后将等待可信设备发起协同投屏。", "power")
        case .listening:
            ("等待连接", "此 Mac 已准备好接收协同投屏。", "dot.radiowaves.left.and.right")
        case .authenticating:
            ("正在验证连接", "正在核对设备身份与会话凭据。", "checkmark.shield")
        case .awaitingApproval:
            ("等待本机批准", "请确认这次请求来自你正在操作的可信设备。", "person.badge.clock")
        case .preparingMedia:
            ("正在准备画面", "身份已确认，正在建立安全的画面管线。", "rectangle.inset.filled")
        case .awaitingAnchor:
            ("等待首个可靠画面", "连接已就绪，正在等待可独立解码的画面。", "photo.badge.arrow.down")
        case .streaming:
            ("正在协同投屏", "已验证解码输出，画面正在这台 Mac 上显示。", "play.rectangle.fill")
        case .recovering:
            ("正在恢复画面", "连接仍然保留，正在等待新的可靠画面。", "arrow.triangle.2.circlepath")
        case .degraded:
            ("投屏受限运行", "画面仍在处理，但部分能力或输出路径已降级。", "exclamationmark.arrow.triangle.2.circlepath")
        case .failed:
            ("连接失败", "当前会话已停止，尚未建立可用画面。", "exclamationmark.triangle.fill")
        }
    }

    static func surfaceProjection(
        phase: MacPrivateReceiverPresentationPhase,
        detail: String,
        icon: String
    ) -> MacPrivateReceiverDashboardSurfaceProjection {
        switch phase {
        case .idle, .listening:
            .init(
                mode: .waiting,
                title: "准备接收投屏",
                detail: "请在另一台设备上选择“发起投屏”。",
                guidance: "连接请求到达后，会先在本机等待你的确认。",
                icon: icon
            )
        case .authenticating, .awaitingApproval, .preparingMedia, .awaitingAnchor:
            .init(mode: .connecting, title: phaseProjection(phase).title, detail: detail, guidance: nil, icon: icon)
        case .streaming:
            .init(mode: .active, title: "正在协同投屏", detail: detail, guidance: nil, icon: icon)
        case .recovering, .degraded:
            .init(
                mode: .recovering,
                title: phaseProjection(phase).title,
                detail: detail,
                guidance: "无需重新连接，请稍候。",
                icon: icon
            )
        case .failed:
            .init(
                mode: .failure,
                title: "未能建立协同连接",
                detail: detail,
                guidance: "请返回发起端查看提示后重试；若问题持续，请检查网络与配对状态。",
                icon: icon
            )
        }
    }

    static func dashboardTone(
        _ tone: MacPrivateReceiverPresentationTone
    ) -> MacPrivateReceiverDashboardTone {
        switch tone {
        case .neutral: .neutral
        case .busy: .busy
        case .waiting: .waiting
        case .success: .success
        case .failure: .failure
        }
    }

    static func reasonDetail(
        _ snapshot: MacPrivateReceiverPresentationSnapshot
    ) -> String? {
        switch snapshot.reason {
        case .none: nil
        case .wirelessEndpointChanged: "无线网络端点已变化，正在重新绑定接收监听。"
        case .listenerRetry:
            snapshot.retryDelayMs == 0
                ? "接收监听将在稍后重试。"
                : "接收监听将在 \(snapshot.retryDelayMs) 毫秒后重试。"
        case .listenerBindFailed: "未能建立接收监听，请检查网络后重试。"
        case .decoderBacklog: "解码输出暂时落后，正在等待新的可靠画面。"
        case .decoderInputFailure: "画面未被解码器接受，正在请求新的可靠画面。"
        case .decoderFatal: "解码器已停止，当前会话无法继续显示画面。"
        case .decoderRebuildFailed: "解码器重建失败，当前会话已停止。"
        case .udpFallback: "低延迟画面链路不可用，正在切换到可靠传输。"
        case .sessionClosed: "远端会话已结束，接收端继续等待新连接。"
        case .sessionFailed: "会话验证或传输失败，请从发起端重新连接。"
        case .softwareVideoPath: "当前使用软件画面路径，性能可能受限。"
        case .inputFailure: "画面仍可用，但远程输入已回到本机控制。"
        case .approvalRejected: "本机未批准这次投屏请求。"
        }
    }

    static func connectionRows(
        _ connection: MacPrivateReceiverConnectionPresentation
    ) -> [MacPrivateReceiverDashboardRow] {
        [
            textRow(id: .deviceName, label: "设备", value: connection.deviceName),
            textRow(id: .peerAddress, label: "远端地址", value: connection.peerAddress),
            textRow(id: .transport, label: "传输方式", value: connection.transport),
            numberRow(id: .sessionGeneration, label: "会话代次", value: connection.sessionGeneration),
            numberRow(id: .streamEpoch, label: "画面流纪元", value: connection.streamEpoch),
        ]
    }

    static func progressRows(
        _ progress: MacPrivateReceiverProgressPresentation
    ) -> [MacPrivateReceiverDashboardRow] {
        [
            countRow(id: .receiverComplete, label: "接收完整帧", value: progress.receiverComplete),
            countRow(id: .decoderSubmitted, label: "提交解码", value: progress.decoderSubmitted),
            countRow(id: .decoderOutput, label: "解码输出", value: progress.decoderOutput),
            countRow(id: .renderCalled, label: "渲染调用", value: progress.renderCalled),
            countRow(id: .presented, label: "屏幕呈现", value: progress.presented),
        ]
    }

    static func textRow(
        id: MacPrivateReceiverDashboardRowID,
        label: String,
        value: String?
    ) -> MacPrivateReceiverDashboardRow {
        let normalized = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let normalized, !normalized.isEmpty else {
            return .init(id: id, label: label, value: "未提供", hasEvidence: false)
        }
        return .init(id: id, label: label, value: normalized)
    }

    static func numberRow(
        id: MacPrivateReceiverDashboardRowID,
        label: String,
        value: UInt64?
    ) -> MacPrivateReceiverDashboardRow {
        guard let value else {
            return .init(id: id, label: label, value: "未提供", hasEvidence: false)
        }
        return .init(id: id, label: label, value: String(value))
    }

    static func countRow(
        id: MacPrivateReceiverDashboardRowID,
        label: String,
        value: MacPrivateReceiverEvidenceCount
    ) -> MacPrivateReceiverDashboardRow {
        .init(id: id, label: label, value: value.displayText, hasEvidence: value.isObserved)
    }
}
