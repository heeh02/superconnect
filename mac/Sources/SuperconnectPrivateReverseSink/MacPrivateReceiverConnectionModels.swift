import Foundation
import SuperconnectCore

public struct MacPrivateReceiverConnectionConfiguration: Sendable {
    public let transport: MacReceiverTransportConfiguration
    public let firstSessionGeneration: PortableSessionGeneration
    public let firstOperationID: PortableSessionOperationID
    public let localEnrollmentKey: PortableSessionArtifactID
    public let origin: PortableSessionOrigin
    public let mediaRole: PortableSessionMediaRole
    public let localIdentity: PortableSessionIdentity

    public init(
        transport: MacReceiverTransportConfiguration,
        firstSessionGeneration: PortableSessionGeneration,
        firstOperationID: PortableSessionOperationID,
        localEnrollmentKey: PortableSessionArtifactID,
        origin: PortableSessionOrigin,
        mediaRole: PortableSessionMediaRole,
        localIdentity: PortableSessionIdentity
    ) {
        self.transport = transport
        self.firstSessionGeneration = firstSessionGeneration
        self.firstOperationID = firstOperationID
        self.localEnrollmentKey = localEnrollmentKey
        self.origin = origin
        self.mediaRole = mediaRole
        self.localIdentity = localIdentity
    }
}

/// Factories are owner scoped. Concrete auth, storage and capability implementations remain
/// independent platform slices and are injected here rather than copied into the connection owner.
public struct MacPrivateReceiverConnectionDependencies {
    public typealias TimerFactory = (
        MacPrivateSessionControlWireContext
    ) throws -> any MacPrivateResponderTimerDriving
    public typealias CredentialStoreFactory = (
        MacPrivateSessionControlWireContext
    ) throws -> any MacPrivateResponderCredentialStore
    public typealias ApprovalFactory = (
        MacPrivateSessionControlWireContext
    ) throws -> any MacPrivateResponderEnrollmentApproving
    public typealias CryptographyFactory = (
        MacPrivateSessionControlWireContext
    ) throws -> any MacPrivateResponderCryptography
    public typealias CapabilityFactory = (
        MacPrivateSessionControlWireContext
    ) throws -> any MacPrivateResponderCapabilityNegotiating

    public let makeTimer: TimerFactory
    public let makeCredentialStore: CredentialStoreFactory
    public let makeApproval: ApprovalFactory
    public let makeCryptography: CryptographyFactory
    public let makeCapability: CapabilityFactory

    public init(
        makeTimer: @escaping TimerFactory,
        makeCredentialStore: @escaping CredentialStoreFactory,
        makeApproval: @escaping ApprovalFactory,
        makeCryptography: @escaping CryptographyFactory,
        makeCapability: @escaping CapabilityFactory
    ) {
        self.makeTimer = makeTimer
        self.makeCredentialStore = makeCredentialStore
        self.makeApproval = makeApproval
        self.makeCryptography = makeCryptography
        self.makeCapability = makeCapability
    }
}

public enum MacPrivateReceiverFrameKind: Equatable, Sendable {
    case video
    case input
}

public struct MacPrivateReceiverAdmittedFrame: Equatable, Sendable {
    public let context: MacPrivateSessionControlWireContext
    /// Always `.video` or `.input`; the connection layer never submits it to a decoder.
    public let frame: MacReceiverWireFrame

    public init(context: MacPrivateSessionControlWireContext, frame: MacReceiverWireFrame) {
        self.context = context
        self.frame = frame
    }
}

/// Complete CONTROL record observed only after the Session reaches Ready/Streaming. This slice
/// deliberately does not parse `video_config` or other post-handshake command schemas.
public struct MacPrivateReceiverPostReadyControl: Equatable, Sendable {
    public let context: MacPrivateSessionControlWireContext
    public let flags: UInt8
    public let payload: Data

    public init(
        context: MacPrivateSessionControlWireContext,
        flags: UInt8,
        payload: Data
    ) {
        self.context = context
        self.flags = flags
        self.payload = payload
    }
}

public enum MacPrivateReceiverConnectionFailureReason: Error, Equatable, Sendable {
    case generationExhausted
    case dependencyConstruction(String)
    case control(MacPrivateResponderSessionCoordinatorFailureReason)
    case sessionNotReady(MacPrivateReceiverFrameKind, PortableSessionPhase?)
    case wireIngress(MacReceiverWireIngressFailure)
    case connection(String)
    case sessionFatal(PortableSessionFatalReason)
}

/// A cached credential was loaded for this canonical peer, but that exact owner ended before
/// reaching Ready. This value carries no secret and remains fenced to all three owner generations.
public struct MacPrivateReceiverCachedCredentialFailure: Equatable, Sendable {
    public let context: MacPrivateSessionControlWireContext
    public let peer: PortableSessionIdentity

    public init(
        context: MacPrivateSessionControlWireContext,
        peer: PortableSessionIdentity
    ) {
        self.context = context
        self.peer = peer
    }
}

/// Listener facts already normalized on the transport's serial owner. The presentation reducer
/// receives no socket, route object, timer or inferred UI phase.
public enum MacPrivateReceiverListenerPresentationFact: Equatable, Sendable {
    case starting
    case listening
    case rebinding(anotherRouteReady: Bool)
    case retryScheduled(delayMs: UInt32, anotherRouteReady: Bool)
    case failed
}

public enum MacPrivateReceiverConnectionEvent: Equatable, Sendable {
    case listener(MacPrivateReceiverListenerPresentationFact)
    case ownerRejected(
        owner: MacReceiverTransportOwnerID,
        wireGeneration: MacReceiverWireGeneration,
        reason: MacPrivateReceiverConnectionFailureReason
    )
    case ownerOpened(MacPrivateSessionControlWireContext)
    case cachedCredentialAuthenticationFailed(MacPrivateReceiverCachedCredentialFailure)
    case ownerPhaseChanged(
        MacPrivateSessionControlWireContext,
        MacReceiverTransportClientPhase
    )
    case sessionReady(MacPrivateSessionControlWireContext)
    case capabilityCommitted(MacPrivateSessionControlWireContext)
    case inputPolicyResolved(
        MacPrivateSessionControlWireContext,
        CollaborationInputPolicy?
    )
    case sessionStreaming(MacPrivateSessionControlWireContext)
    case ownerFailed(
        MacPrivateSessionControlWireContext,
        MacPrivateReceiverConnectionFailureReason
    )
    case ownerReleased(
        MacPrivateSessionControlWireContext,
        MacReceiverTransportClientPhase
    )
    case transportFatal(MacReceiverTransportFailure)
}

public struct MacPrivateReceiverConnectionCallbacks {
    public var onEvent: (MacPrivateReceiverConnectionEvent) -> Void
    public var onAdmittedFrame: (MacPrivateReceiverAdmittedFrame) -> Void
    public var onPostReadyControl: (MacPrivateReceiverPostReadyControl) -> Void

    public init(
        onEvent: @escaping (MacPrivateReceiverConnectionEvent) -> Void = { _ in },
        onAdmittedFrame: @escaping (MacPrivateReceiverAdmittedFrame) -> Void = { _ in },
        onPostReadyControl: @escaping (MacPrivateReceiverPostReadyControl) -> Void = { _ in }
    ) {
        self.onEvent = onEvent
        self.onAdmittedFrame = onAdmittedFrame
        self.onPostReadyControl = onPostReadyControl
    }
}

public enum MacPrivateReceiverConnectionCommandResult: Equatable, Sendable {
    case applied
    case ownerUnavailable
    case staleGeneration
    case failedClosed
}

public struct MacPrivateReceiverConnectionOwnerSnapshot: Equatable, Sendable {
    public let context: MacPrivateSessionControlWireContext
    public let transportPhase: MacReceiverTransportClientPhase
    public let sessionPhase: PortableSessionPhase?
    public let wireIngressReleased: Bool
}

public struct MacPrivateReceiverConnectionSnapshot: Equatable, Sendable {
    public let owners: [MacReceiverTransportOwnerID: MacPrivateReceiverConnectionOwnerSnapshot]
    public let nextSessionGeneration: PortableSessionGeneration?
}
