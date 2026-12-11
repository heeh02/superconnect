import Foundation
import SuperconnectCore

/// Stable identity assigned before authentication. Zero is reserved so stale/default values cannot
/// accidentally address a live connection.
public struct MacReceiverTransportOwnerID: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt64

    public init?(rawValue: UInt64) {
        guard rawValue != 0 else { return nil }
        self.rawValue = rawValue
    }
}

public enum MacReceiverTransportRoute: Hashable, Sendable {
    case wired
    case wireless
}

/// `.automatic` constrains the Network.framework listener to the route's interface type. The
/// all-interface option exists for loopback validation and explicitly coordinated deployments.
public enum MacReceiverNetworkScope: Equatable, Sendable {
    case automatic
    case allInterfaces
}

public struct MacReceiverListenerConfiguration: Equatable, Sendable {
    public let port: UInt16
    public let networkScope: MacReceiverNetworkScope

    public init(port: UInt16, networkScope: MacReceiverNetworkScope = .automatic) {
        self.port = port
        self.networkScope = networkScope
    }
}

public struct MacReceiverTransportConfiguration: Equatable, Sendable {
    public static let standardWirelessPort: UInt16 = 8_888

    public let wired: MacReceiverListenerConfiguration?
    public let wireless: MacReceiverListenerConfiguration?
    public let maximumPendingClients: UInt32
    public let retryDelaysMs: [UInt64]
    public let firstOperationID: UInt64
    public let firstOwnerID: UInt64

    public init(
        wired: MacReceiverListenerConfiguration? = nil,
        wireless: MacReceiverListenerConfiguration? = .init(port: standardWirelessPort),
        maximumPendingClients: UInt32 = 4,
        retryDelaysMs: [UInt64] = [100, 250, 500, 1_000, 2_000],
        firstOperationID: UInt64 = 1,
        firstOwnerID: UInt64 = 1
    ) throws {
        guard wired != nil || wireless != nil, firstOwnerID != 0 else {
            throw MacReceiverTransportFailure.invalidConfiguration
        }
        _ = try PortableListenerLifecycleConfiguration(
            wiredEnabled: wired != nil,
            retryDelaysMs: retryDelaysMs,
            firstOperationID: firstOperationID
        )
        _ = try PortableAdmissionConfiguration(maxPending: maximumPendingClients)
        self.wired = wired
        self.wireless = wireless
        self.maximumPendingClients = maximumPendingClients
        self.retryDelaysMs = retryDelaysMs
        self.firstOperationID = firstOperationID
        self.firstOwnerID = firstOwnerID
    }
}

public enum MacReceiverTransportClientPhase: Equatable, Sendable {
    case pending
    case active
}

public enum MacReceiverTransportRejection: Equatable, Sendable {
    case busy
    case capacity
}

public enum MacReceiverTransportEvent: Equatable, Sendable {
    case listenerStatus(PortableListenerStatusUpdate)
    case listenerReady(route: MacReceiverTransportRoute, port: UInt16)
    case listenerIssue(route: MacReceiverTransportRoute, message: String)
    case pendingClientAccepted(owner: MacReceiverTransportOwnerID, route: MacReceiverTransportRoute)
    case clientReady(owner: MacReceiverTransportOwnerID)
    case wireIngressOpened(
        owner: MacReceiverTransportOwnerID,
        generation: MacReceiverWireGeneration
    )
    case wireIngressFailed(
        owner: MacReceiverTransportOwnerID,
        generation: MacReceiverWireGeneration,
        failure: MacReceiverWireIngressFailure
    )
    case wireIngressReleased(
        owner: MacReceiverTransportOwnerID,
        generation: MacReceiverWireGeneration
    )
    case clientPairingPrompted(owner: MacReceiverTransportOwnerID)
    case clientClaimedActive(owner: MacReceiverTransportOwnerID)
    case clientRejected(owner: MacReceiverTransportOwnerID, reason: MacReceiverTransportRejection)
    case pendingClientReleased(owner: MacReceiverTransportOwnerID)
    case activeClientReleased(owner: MacReceiverTransportOwnerID)
    case connectionIssue(owner: MacReceiverTransportOwnerID, message: String)
    case fatalFailure(MacReceiverTransportFailure)
}

/// Result of a command admitted by the transport's single serial owner. A socket becoming ready is
/// deliberately not a successful authentication command.
public enum MacReceiverTransportCommandResult: Equatable, Sendable {
    case applied
    case ownerUnavailable
    case invalidPhase
    case failedClosed
}

public enum MacReceiverTransportSendResult: Equatable, Sendable {
    case sent
    case ownerUnavailable
    case failed(String)
}

public struct MacReceiverTransportCallbacks {
    public var onEvent: (MacReceiverTransportEvent) -> Void
    public var onReceive: (MacReceiverTransportOwnerID, Data) -> Void
    /// Raw socket bytes tagged with the owner-scoped generation. Production secure receiver
    /// composition consumes this callback and lets the responder Session perform the only decode.
    public var onRawBytes: (
        MacReceiverTransportOwnerID,
        MacReceiverWireGeneration,
        Data
    ) -> Void
    public var onWireFrame: (MacReceiverTransportOwnerID, MacReceiverWireFrame) -> Void
    public var onSendCompleted: (MacReceiverTransportOwnerID, MacReceiverTransportSendResult) -> Void

    public init(
        onEvent: @escaping (MacReceiverTransportEvent) -> Void = { _ in },
        onReceive: @escaping (MacReceiverTransportOwnerID, Data) -> Void = { _, _ in },
        onRawBytes: @escaping (
            MacReceiverTransportOwnerID,
            MacReceiverWireGeneration,
            Data
        ) -> Void = { _, _, _ in },
        onWireFrame: @escaping (
            MacReceiverTransportOwnerID,
            MacReceiverWireFrame
        ) -> Void = { _, _ in },
        onSendCompleted: @escaping (
            MacReceiverTransportOwnerID,
            MacReceiverTransportSendResult
        ) -> Void = { _, _ in }
    ) {
        self.onEvent = onEvent
        self.onReceive = onReceive
        self.onRawBytes = onRawBytes
        self.onWireFrame = onWireFrame
        self.onSendCompleted = onSendCompleted
    }
}

public enum MacReceiverTransportFailure: Error, Equatable, Sendable {
    case invalidConfiguration
    case portableCoreUnavailable(String)
    case identifierSpaceExhausted
    case invariantViolation(String)
}

public struct MacReceiverTransportSnapshot: Equatable, Sendable {
    public let listener: PortableListenerLifecycleSnapshot
    public let admission: PortableAdmissionSnapshot
    public let clients: [MacReceiverTransportOwnerID: MacReceiverTransportClientPhase]
    public let wireGenerations: [MacReceiverTransportOwnerID: MacReceiverWireGeneration]
    public let failedClosed: Bool

    public init(
        listener: PortableListenerLifecycleSnapshot,
        admission: PortableAdmissionSnapshot,
        clients: [MacReceiverTransportOwnerID: MacReceiverTransportClientPhase],
        wireGenerations: [MacReceiverTransportOwnerID: MacReceiverWireGeneration] = [:],
        failedClosed: Bool
    ) {
        self.listener = listener
        self.admission = admission
        self.clients = clients
        self.wireGenerations = wireGenerations
        self.failedClosed = failedClosed
    }
}

extension MacReceiverTransportRoute {
    var portable: PortableListenerRoute {
        switch self {
        case .wired: .wired
        case .wireless: .wireless
        }
    }
}

extension PortableListenerRoute {
    var macReceiverTransport: MacReceiverTransportRoute {
        switch self {
        case .wired: .wired
        case .wireless: .wireless
        }
    }
}

extension MacReceiverTransportOwnerID {
    var portable: PortableAdmissionOwnerID {
        // This type has already rejected zero, which is the portable type's only invalid value.
        PortableAdmissionOwnerID(rawValue: rawValue)!
    }
}

extension PortableAdmissionOwnerID {
    var macReceiverTransport: MacReceiverTransportOwnerID {
        MacReceiverTransportOwnerID(rawValue: rawValue)!
    }
}
