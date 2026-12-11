public struct PortableListenerEndpointGeneration: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt64

    public init?(rawValue: UInt64) {
        guard rawValue != 0 else { return nil }
        self.rawValue = rawValue
    }
}

public struct PortableListenerAttemptID: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt64

    public init?(rawValue: UInt64) {
        guard rawValue != 0 else { return nil }
        self.rawValue = rawValue
    }
}

public struct PortableListenerTimerToken: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt64

    public init?(rawValue: UInt64) {
        guard rawValue != 0 else { return nil }
        self.rawValue = rawValue
    }
}

public struct PortableListenerLifecycleConfiguration: Equatable, Sendable {
    public static let maximumBackoffSteps = 8
    public static let maximumRetryDelayMs: UInt64 = 60_000

    public let wiredEnabled: Bool
    public let retryDelaysMs: [UInt64]
    public let firstOperationID: UInt64

    public init(
        wiredEnabled: Bool,
        retryDelaysMs: [UInt64],
        firstOperationID: UInt64 = 1
    ) throws {
        guard !retryDelaysMs.isEmpty,
              retryDelaysMs.count <= Self.maximumBackoffSteps,
              firstOperationID != 0 else {
            throw PortableReceiverControlError.invalidConfiguration
        }
        for (index, delay) in retryDelaysMs.enumerated() {
            guard delay > 0,
                  delay <= Self.maximumRetryDelayMs,
                  index == 0 || delay >= retryDelaysMs[index - 1] else {
                throw PortableReceiverControlError.invalidConfiguration
            }
        }
        self.wiredEnabled = wiredEnabled
        self.retryDelaysMs = retryDelaysMs
        self.firstOperationID = firstOperationID
    }
}

public enum PortableListenerRoute: UInt32, Equatable, Sendable {
    case wired = 1
    case wireless = 2
}

public enum PortableListenerPhase: UInt32, Equatable, Sendable {
    case stopped = 1
    case binding = 2
    case listening = 3
    case waitingRetry = 4
}

public enum PortableListenerStatus: UInt32, Equatable, Sendable {
    case appStarted = 1
    case appStopped = 2
    case binding = 3
    case listening = 4
    case retryScheduled = 5
    case endpointUnavailable = 6
    case routeStopped = 7
    case identifierSpaceExhausted = 8
}

public enum PortableListenerLifecycleEvent: Equatable, Sendable {
    case appStarted
    case appStopped
    case wirelessEndpointAvailable(PortableListenerEndpointGeneration)
    case wirelessEndpointChanged(PortableListenerEndpointGeneration)
    case wirelessEndpointUnavailable(PortableListenerEndpointGeneration)
    case bindSucceeded(route: PortableListenerRoute, attemptID: PortableListenerAttemptID)
    case bindFailed(route: PortableListenerRoute, attemptID: PortableListenerAttemptID)
    case timerFired(route: PortableListenerRoute, token: PortableListenerTimerToken)
}

public struct PortableListenerStatusUpdate: Equatable, Sendable {
    public let route: PortableListenerRoute?
    public let status: PortableListenerStatus
    public let endpointGeneration: PortableListenerEndpointGeneration?
    public let attemptID: PortableListenerAttemptID?
    public let retryToken: PortableListenerTimerToken?
    public let delayMs: UInt64
    public let backoffStep: UInt32

    public init(
        route: PortableListenerRoute? = nil,
        status: PortableListenerStatus,
        endpointGeneration: PortableListenerEndpointGeneration? = nil,
        attemptID: PortableListenerAttemptID? = nil,
        retryToken: PortableListenerTimerToken? = nil,
        delayMs: UInt64 = 0,
        backoffStep: UInt32 = 0
    ) {
        self.route = route
        self.status = status
        self.endpointGeneration = endpointGeneration
        self.attemptID = attemptID
        self.retryToken = retryToken
        self.delayMs = delayMs
        self.backoffStep = backoffStep
    }
}

public enum PortableListenerLifecycleEffect: Equatable, Sendable {
    case startListener(
        route: PortableListenerRoute,
        endpointGeneration: PortableListenerEndpointGeneration?,
        attemptID: PortableListenerAttemptID
    )
    case stopListener(route: PortableListenerRoute, attemptID: PortableListenerAttemptID)
    case armTimer(route: PortableListenerRoute, token: PortableListenerTimerToken, delayMs: UInt64)
    case cancelTimer(route: PortableListenerRoute, token: PortableListenerTimerToken)
    case status(PortableListenerStatusUpdate)
}

public struct PortableListenerRouteSnapshot: Equatable, Sendable {
    public let phase: PortableListenerPhase
    public let endpointGeneration: PortableListenerEndpointGeneration?
    public let attemptID: PortableListenerAttemptID?
    public let retryToken: PortableListenerTimerToken?
    public let backoffStep: UInt32

    public init(
        phase: PortableListenerPhase,
        endpointGeneration: PortableListenerEndpointGeneration? = nil,
        attemptID: PortableListenerAttemptID? = nil,
        retryToken: PortableListenerTimerToken? = nil,
        backoffStep: UInt32 = 0
    ) {
        self.phase = phase
        self.endpointGeneration = endpointGeneration
        self.attemptID = attemptID
        self.retryToken = retryToken
        self.backoffStep = backoffStep
    }
}

public struct PortableListenerLifecycleSnapshot: Equatable, Sendable {
    public let running: Bool
    public let wiredEnabled: Bool
    public let wirelessObservationGeneration: PortableListenerEndpointGeneration?
    public let wirelessEndpointGeneration: PortableListenerEndpointGeneration?
    public let wired: PortableListenerRouteSnapshot
    public let wireless: PortableListenerRouteSnapshot
    public let nextOperationID: UInt64

    public init(
        running: Bool,
        wiredEnabled: Bool,
        wirelessObservationGeneration: PortableListenerEndpointGeneration?,
        wirelessEndpointGeneration: PortableListenerEndpointGeneration?,
        wired: PortableListenerRouteSnapshot,
        wireless: PortableListenerRouteSnapshot,
        nextOperationID: UInt64
    ) {
        self.running = running
        self.wiredEnabled = wiredEnabled
        self.wirelessObservationGeneration = wirelessObservationGeneration
        self.wirelessEndpointGeneration = wirelessEndpointGeneration
        self.wired = wired
        self.wireless = wireless
        self.nextOperationID = nextOperationID
    }
}
