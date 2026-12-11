import Foundation

/// UI-only receiver phases. Runtime adapters may project their typed facts into these values later;
/// this target does not infer a phase from sockets, codec callbacks, timers or window state.
public enum MacPrivateReceiverDashboardStage: String, CaseIterable, Equatable, Sendable {
    case idle
    case listening
    case authenticating
    case awaitingApproval
    case preparingMedia
    case awaitingAnchor
    case streaming
    case recovering
    case degraded
    case failed
}

public enum MacPrivateReceiverDashboardTone: Equatable, Sendable {
    case neutral
    case busy
    case waiting
    case success
    case failure
}

/// A counter is unavailable until a real subsystem provides evidence. In particular, `.unavailable`
/// must not be projected as zero because zero falsely claims that the boundary was observed.
public enum MacPrivateReceiverEvidenceCount: Equatable, Sendable {
    case unavailable
    case observed(UInt64)

    public var displayText: String {
        switch self {
        case .unavailable: "未提供"
        case .observed(let count): String(count)
        }
    }
}

public struct MacPrivateReceiverConnectionPresentation: Equatable, Sendable {
    public let deviceName: String?
    public let peerAddress: String?
    public let transport: String?
    public let sessionGeneration: UInt64?
    public let streamEpoch: UInt64?

    public init(
        deviceName: String? = nil,
        peerAddress: String? = nil,
        transport: String? = nil,
        sessionGeneration: UInt64? = nil,
        streamEpoch: UInt64? = nil
    ) {
        self.deviceName = deviceName
        self.peerAddress = peerAddress
        self.transport = transport
        self.sessionGeneration = sessionGeneration
        self.streamEpoch = streamEpoch
    }
}

public struct MacPrivateReceiverProgressPresentation: Equatable, Sendable {
    public let receiverComplete: MacPrivateReceiverEvidenceCount
    public let decoderSubmitted: MacPrivateReceiverEvidenceCount
    public let decoderOutput: MacPrivateReceiverEvidenceCount
    public let renderCalled: MacPrivateReceiverEvidenceCount
    /// Keep unavailable unless a trustworthy platform presentation callback exists.
    public let presented: MacPrivateReceiverEvidenceCount

    public init(
        receiverComplete: MacPrivateReceiverEvidenceCount = .unavailable,
        decoderSubmitted: MacPrivateReceiverEvidenceCount = .unavailable,
        decoderOutput: MacPrivateReceiverEvidenceCount = .unavailable,
        renderCalled: MacPrivateReceiverEvidenceCount = .unavailable,
        presented: MacPrivateReceiverEvidenceCount = .unavailable
    ) {
        self.receiverComplete = receiverComplete
        self.decoderSubmitted = decoderSubmitted
        self.decoderOutput = decoderOutput
        self.renderCalled = renderCalled
        self.presented = presented
    }
}

/// Complete value-only input for the dashboard. It owns no callbacks, reference objects or effects.
public struct MacPrivateReceiverDashboardPresentation: Equatable, Sendable {
    public let snapshot: MacPrivateReceiverPresentationSnapshot
    public let detail: String?
    public let connection: MacPrivateReceiverConnectionPresentation
    public let progress: MacPrivateReceiverProgressPresentation

    public init(
        snapshot: MacPrivateReceiverPresentationSnapshot,
        detail: String? = nil,
        connection: MacPrivateReceiverConnectionPresentation = .init(),
        progress: MacPrivateReceiverProgressPresentation = .init()
    ) {
        self.snapshot = snapshot
        self.detail = detail
        self.connection = connection
        self.progress = progress
    }

    public static func detached() -> Self {
        .init(snapshot: .detached())
    }

    public static func unavailable(detail: String) -> Self {
        .init(snapshot: .unavailable(), detail: detail)
    }

    public var stage: MacPrivateReceiverDashboardStage {
        switch snapshot.phase {
        case .idle: .idle
        case .listening: .listening
        case .authenticating: .authenticating
        case .awaitingApproval: .awaitingApproval
        case .preparingMedia: .preparingMedia
        case .awaitingAnchor: .awaitingAnchor
        case .streaming: .streaming
        case .recovering: .recovering
        case .degraded: .degraded
        case .failed: .failed
        }
    }
}

public enum MacPrivateReceiverDashboardRowID: String, Equatable, Hashable, Sendable {
    case deviceName
    case peerAddress
    case transport
    case sessionGeneration
    case streamEpoch
    case receiverComplete
    case decoderSubmitted
    case decoderOutput
    case renderCalled
    case presented
}

public struct MacPrivateReceiverDashboardRow: Identifiable, Equatable, Sendable {
    public let id: MacPrivateReceiverDashboardRowID
    public let label: String
    public let value: String
    public let hasEvidence: Bool

    public init(
        id: MacPrivateReceiverDashboardRowID,
        label: String,
        value: String,
        hasEvidence: Bool = true
    ) {
        self.id = id
        self.label = label
        self.value = value
        self.hasEvidence = hasEvidence
    }
}
