public struct PortableAdmissionOwnerID: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt64

    public init?(rawValue: UInt64) {
        guard rawValue != 0 else { return nil }
        self.rawValue = rawValue
    }
}

public struct PortableAdmissionTimerToken: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt64

    public init?(rawValue: UInt64) {
        guard rawValue != 0 else { return nil }
        self.rawValue = rawValue
    }
}

public struct PortableAdmissionConfiguration: Equatable, Sendable {
    public static let maximumPending = 64

    public let maxPending: UInt32

    public init(maxPending: UInt32) throws {
        guard maxPending > 0, maxPending <= UInt32(Self.maximumPending) else {
            throw PortableReceiverControlError.invalidConfiguration
        }
        self.maxPending = maxPending
    }
}

public enum PortableAdmissionTimerKind: UInt32, Equatable, Sendable {
    case authentication = 1
    case pairing = 2
}

public enum PortableAdmissionEvent: Equatable, Sendable {
    case accepted(owner: PortableAdmissionOwnerID)
    case pairingPrompt(owner: PortableAdmissionOwnerID)
    case authenticated(owner: PortableAdmissionOwnerID)
    case timedOut(owner: PortableAdmissionOwnerID, token: PortableAdmissionTimerToken)
    case closed(owner: PortableAdmissionOwnerID)
}

public enum PortableAdmissionEffect: Equatable, Sendable {
    case armTimer(
        owner: PortableAdmissionOwnerID,
        token: PortableAdmissionTimerToken,
        kind: PortableAdmissionTimerKind,
        timeoutMs: UInt64
    )
    case cancelTimer(owner: PortableAdmissionOwnerID, token: PortableAdmissionTimerToken)
    case claim(owner: PortableAdmissionOwnerID)
    case rejectBusy(owner: PortableAdmissionOwnerID)
    case rejectCapacity(owner: PortableAdmissionOwnerID)
    case close(owner: PortableAdmissionOwnerID)
    case pendingReleased(owner: PortableAdmissionOwnerID)
    case activeReleased(owner: PortableAdmissionOwnerID)
}

public struct PortableAdmissionSnapshot: Equatable, Sendable {
    public let activeOwner: PortableAdmissionOwnerID?
    public let pendingCount: UInt32
    public let maxPending: UInt32

    public init(
        activeOwner: PortableAdmissionOwnerID?,
        pendingCount: UInt32,
        maxPending: UInt32
    ) {
        self.activeOwner = activeOwner
        self.pendingCount = pendingCount
        self.maxPending = maxPending
    }
}
