import SuperconnectCore

public enum MacPrivateReceiverPresentationPhase: UInt32, Equatable, Sendable {
    case idle = 1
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

public enum MacPrivateReceiverPresentationControl: UInt32, Equatable, Sendable {
    case unavailable = 0
    case local
    case arming
    case remote
    case releasing
}

public enum MacPrivateReceiverPresentationTone: UInt32, Equatable, Sendable {
    case neutral = 1
    case busy
    case waiting
    case success
    case failure
}

public enum MacPrivateReceiverPresentationReason: UInt32, Equatable, Sendable {
    case none = 0
    case wirelessEndpointChanged
    case listenerRetry
    case listenerBindFailed
    case decoderBacklog
    case decoderInputFailure
    case decoderFatal
    case decoderRebuildFailed
    case udpFallback
    case sessionClosed
    case sessionFailed
    case softwareVideoPath
    case inputFailure
    case approvalRejected
}

public enum MacPrivateReceiverPresentationAction: UInt32, Equatable, Sendable {
    case none = 0
    case rebindWirelessListener
    case retryListener
    case requestAnchor
    case rebuildDecoderAndRequestAnchor
    case fallBackToReliableTransport
    case resumeListening
}

public enum MacPrivateReceiverPresentationRejection: Equatable, Sendable {
    case none
    case invalidGeneration
    case staleGeneration
    case activeOwner
    case unsupportedInput
    case invalidMediaFact
    case staleProgressRevision
    case coreUnavailable
}

/// Immutable value copied from the Rust reducer. It owns no C pointer or platform object.
public struct MacPrivateReceiverPresentationSnapshot: Equatable, Sendable {
    public let phase: MacPrivateReceiverPresentationPhase
    public let control: MacPrivateReceiverPresentationControl
    public let tone: MacPrivateReceiverPresentationTone
    public let reason: MacPrivateReceiverPresentationReason
    public let action: MacPrivateReceiverPresentationAction
    public let noticeReason: MacPrivateReceiverPresentationReason
    public let noticeAction: MacPrivateReceiverPresentationAction
    public let projection: PortableCapabilityProjection
    public let mediaProgressPhase: PortableReceiverProgressPhase
    public let mediaBottleneck: PortableReceiverProgressBottleneckStage
    public let mediaFatalReason: PortableReceiverProgressFatalReason?
    public let generation: UInt64
    public let progressRevision: UInt64
    public let videoWidth: UInt32
    public let videoHeight: UInt32
    public let retryDelayMs: UInt32
    public let listenerReady: Bool
    public let anchorDecoded: Bool
    public let anchorPresented: Bool
    public let showsVideo: Bool
    public let outputPathKnown: Bool
    public let softwareVideoPath: Bool
    public let inputReturnSupported: Bool

    public static func detached(inputReturnSupported: Bool = false) -> Self {
        .init(
            phase: .idle,
            control: .unavailable,
            tone: .neutral,
            reason: .none,
            action: .none,
            noticeReason: .none,
            noticeAction: .none,
            projection: .extend,
            mediaProgressPhase: .awaitingAnchor,
            mediaBottleneck: .awaitingAnchor,
            mediaFatalReason: nil,
            generation: 0,
            progressRevision: 0,
            videoWidth: 0,
            videoHeight: 0,
            retryDelayMs: 0,
            listenerReady: false,
            anchorDecoded: false,
            anchorPresented: false,
            showsVideo: false,
            outputPathKnown: false,
            softwareVideoPath: false,
            inputReturnSupported: inputReturnSupported
        )
    }

    public static func unavailable(inputReturnSupported: Bool = false) -> Self {
        .init(
            phase: .failed,
            control: .unavailable,
            tone: .failure,
            reason: .sessionFailed,
            action: .none,
            noticeReason: .none,
            noticeAction: .none,
            projection: .extend,
            mediaProgressPhase: .awaitingAnchor,
            mediaBottleneck: .awaitingAnchor,
            mediaFatalReason: nil,
            generation: 0,
            progressRevision: 0,
            videoWidth: 0,
            videoHeight: 0,
            retryDelayMs: 0,
            listenerReady: false,
            anchorDecoded: false,
            anchorPresented: false,
            showsVideo: false,
            outputPathKnown: false,
            softwareVideoPath: false,
            inputReturnSupported: inputReturnSupported
        )
    }
}

public struct MacPrivateReceiverPresentationUpdate: Equatable, Sendable {
    public let accepted: Bool
    public let changed: Bool
    public let rejection: MacPrivateReceiverPresentationRejection
    public let snapshot: MacPrivateReceiverPresentationSnapshot
}

public enum MacPrivateReceiverPresentationError: Error, Equatable, Sendable {
    case unavailable
    case unsupportedABI(expected: UInt32, actual: UInt32)
    case coreFailure(Int32)
    case malformedResult
}

/// Concrete platform facts accepted by the single-owner Rust presentation reducer.
public enum MacPrivateReceiverPresentationFact: Equatable, Sendable {
    case listenerStarting
    case listenerListening
    case listenerRebinding(anotherRouteReady: Bool)
    case listenerRetryScheduled(delayMs: UInt32, anotherRouteReady: Bool)
    case listenerFailed
    case admissionAccepted(generation: UInt64)
    case admissionAwaitingApproval(generation: UInt64)
    case admissionAuthenticated(generation: UInt64)
    case admissionRejected(generation: UInt64)
    case capabilityCommitted(generation: UInt64, projection: PortableCapabilityProjection)
    case sessionReady(generation: UInt64)
    case sessionClosed(generation: UInt64)
    case sessionFailed(generation: UInt64)
    case mediaConfigured(generation: UInt64, width: UInt32, height: UInt32)
    case mediaAwaitingAnchor(generation: UInt64, reason: MacPrivateReceiverPresentationReason)
    case mediaAnchorDecoded(generation: UInt64)
    case mediaRecoveryStarted(generation: UInt64, reason: MacPrivateReceiverPresentationReason)
    case mediaHealthy(generation: UInt64, zeroCopy: Bool)
    case mediaDegraded(generation: UInt64, reason: MacPrivateReceiverPresentationReason)
    case mediaFailed(generation: UInt64, reason: MacPrivateReceiverPresentationReason)
    case mediaProgress(
        generation: UInt64,
        revision: UInt64,
        phase: PortableReceiverProgressPhase,
        bottleneck: PortableReceiverProgressBottleneckStage,
        fatalReason: PortableReceiverProgressFatalReason?
    )
    case inputLocal(generation: UInt64)
    case inputArming(generation: UInt64)
    case inputRemote(generation: UInt64)
    case inputReleasing(generation: UInt64)
    case inputUnavailable(generation: UInt64)
    case inputFailed(generation: UInt64)
}
