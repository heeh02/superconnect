public enum PortableReceiverProgressStage: UInt32, CaseIterable, Equatable, Sendable {
    case receiverComplete = 1
    case decoderSubmit
    case decoderOutput
    case renderCalled
    case presented
}

public enum PortableReceiverProgressPhase: UInt32, Equatable, Sendable {
    case awaitingAnchor = 1
    case active
    case recovering
    case fatal
}

public enum PortableReceiverProgressFatalReason: UInt32, Equatable, Sendable {
    case decoder = 1
    case renderer
    case surface
    case `internal`
}

public enum PortableReceiverProgressIgnoreReason: UInt32, CaseIterable, Equatable, Sendable {
    case staleGeneration = 1
    case duplicate
    case outOfOrder
    case capacity
    case invalidFact
    case timestampRegression
    case staleFrame
    case awaitingAnchor
    case fatal
}

public enum PortableReceiverProgressBottleneckStage: UInt32, Equatable, Sendable {
    case none = 0
    case awaitingAnchor
    case decoderSubmit
    case decoderOutput
    case renderCalled
    case presented
    case fatal
}

public enum PortableReceiverProgressEvent: Equatable, Sendable {
    case receiverComplete(
        generation: UInt64,
        sourceFrameID: UInt64,
        observedAtUS: UInt64,
        anchor: Bool
    )
    case decoderSubmit(generation: UInt64, sourceFrameID: UInt64, observedAtUS: UInt64)
    case decoderOutput(generation: UInt64, sourceFrameID: UInt64, observedAtUS: UInt64)
    case renderCalled(generation: UInt64, sourceFrameID: UInt64, observedAtUS: UInt64)
    /// Must only be emitted by a trustworthy platform presentation callback.
    case presented(generation: UInt64, sourceFrameID: UInt64, observedAtUS: UInt64)
    /// Retires a rendered frame when the platform cannot observe actual presentation.
    case observationEnded(generation: UInt64, sourceFrameID: UInt64, observedAtUS: UInt64)
    case awaitingAnchor(generation: UInt64, observedAtUS: UInt64)
    case recoveryStarted(generation: UInt64, observedAtUS: UInt64)
    case fatal(
        generation: UInt64,
        observedAtUS: UInt64,
        reason: PortableReceiverProgressFatalReason
    )
    case reset(generation: UInt64, observedAtUS: UInt64)
}

public enum PortableReceiverProgressEffect: Equatable, Sendable {
    case stageRecorded(
        generation: UInt64,
        stage: PortableReceiverProgressStage,
        sourceFrameID: UInt64,
        tracked: Bool,
        anchorActivated: Bool
    )
    case phaseChanged(
        generation: UInt64,
        previous: PortableReceiverProgressPhase,
        current: PortableReceiverProgressPhase,
        flushedFrames: UInt64
    )
    case fatalLatched(
        generation: UInt64,
        previous: PortableReceiverProgressPhase,
        reason: PortableReceiverProgressFatalReason,
        flushedFrames: UInt64
    )
    case observationEnded(generation: UInt64, sourceFrameID: UInt64)
    case ignored(
        generation: UInt64,
        reason: PortableReceiverProgressIgnoreReason,
        stage: PortableReceiverProgressStage?,
        sourceFrameID: UInt64?
    )
}

public struct PortableReceiverProgressStageMetric: Equatable, Sendable {
    public let count: UInt64
    public let latestSourceFrameID: UInt64?
    public let latestObservedAtUS: UInt64?

    public init(count: UInt64, latestSourceFrameID: UInt64?, latestObservedAtUS: UInt64?) {
        self.count = count
        self.latestSourceFrameID = latestSourceFrameID
        self.latestObservedAtUS = latestObservedAtUS
    }
}

public struct PortableReceiverProgressStages: Equatable, Sendable {
    public let receiverComplete: PortableReceiverProgressStageMetric
    public let decoderSubmit: PortableReceiverProgressStageMetric
    public let decoderOutput: PortableReceiverProgressStageMetric
    public let renderCalled: PortableReceiverProgressStageMetric
    public let presented: PortableReceiverProgressStageMetric

    public subscript(stage: PortableReceiverProgressStage) -> PortableReceiverProgressStageMetric {
        switch stage {
        case .receiverComplete: receiverComplete
        case .decoderSubmit: decoderSubmit
        case .decoderOutput: decoderOutput
        case .renderCalled: renderCalled
        case .presented: presented
        }
    }
}

public struct PortableReceiverProgressLatency: Equatable, Sendable {
    public let lastUS: UInt64
    public let maxUS: UInt64
}

public struct PortableReceiverProgressTransitions: Equatable, Sendable {
    public let receiverCompleteToDecoderSubmit: PortableReceiverProgressLatency
    public let decoderSubmitToDecoderOutput: PortableReceiverProgressLatency
    public let decoderOutputToRenderCalled: PortableReceiverProgressLatency
    public let renderCalledToPresented: PortableReceiverProgressLatency
}

public struct PortableReceiverProgressBottleneck: Equatable, Sendable {
    public let stage: PortableReceiverProgressBottleneckStage
    public let sourceFrameID: UInt64?
    public let sinceUS: UInt64
    public let ageUS: UInt64

    public init(
        stage: PortableReceiverProgressBottleneckStage,
        sourceFrameID: UInt64?,
        sinceUS: UInt64,
        ageUS: UInt64
    ) {
        self.stage = stage
        self.sourceFrameID = sourceFrameID
        self.sinceUS = sinceUS
        self.ageUS = ageUS
    }
}

public struct PortableReceiverProgressSnapshot: Equatable, Sendable {
    public let phase: PortableReceiverProgressPhase
    public let fatalReason: PortableReceiverProgressFatalReason?
    public let generation: UInt64
    public let phaseSinceUS: UInt64
    public let phaseAgeUS: UInt64
    public let latestEventAtUS: UInt64
    public let trackedFrames: UInt32
    public let inFlightFrames: UInt32
    public let stages: PortableReceiverProgressStages
    public let transitions: PortableReceiverProgressTransitions
    public let ignoredCounts: [PortableReceiverProgressIgnoreReason: UInt64]
    public let bottleneck: PortableReceiverProgressBottleneck
    public let resetCount: UInt64
    public let recoveryCount: UInt64
    public let fatalCount: UInt64

    public func ignoredCount(for reason: PortableReceiverProgressIgnoreReason) -> UInt64 {
        ignoredCounts[reason, default: 0]
    }
}

public enum PortableReceiverProgressError: Error, Equatable {
    case unavailable
    case invalidConfiguration
    case unsupportedABI(expected: UInt32, actual: UInt32)
    case coreFailure(Int32)
    case malformedResult
}
