import Foundation
import SuperconnectCore

struct MacPrivateReceiverServiceOwnerRecord {
    let context: MacPrivateSessionControlWireContext
    let control: MacPrivateReceiverMediaControlDriver
    let classifier: MacPrivateReceiverPostReadyControlClassifier
    let media: MacPrivateReceiverMediaOwnerRuntime
    var transportPhase: MacReceiverTransportClientPhase = .pending
    var sessionReady = false
    var capabilityCommitted = false
    /// The intent binding belongs to this exact owner/session. It must not be
    /// promoted to the displayed policy when another owner is foreground.
    var inputPolicy: CollaborationInputPolicy?
    var streamingStarted = false
    var recovery = MacPrivateReceiverRecoveryCoordinator()
    var releaseRequested = false
}

struct MacPrivateReceiverProgressFact: Equatable {
    let generation: UInt64
    let phase: PortableReceiverProgressPhase
    let bottleneck: PortableReceiverProgressBottleneckStage
    let fatalReason: PortableReceiverProgressFatalReason?
}

public typealias MacPrivateReceiverServiceApprovalCompletion = @MainActor (
    Result<Bool, MacPrivateResponderPlatformError>
) -> Void

/// Existing-window approval presentation. Both request delivery and completion execute on the main
/// actor; the responder driver still fences duplicate, cancelled and stale operation tickets.
public typealias MacPrivateReceiverServiceApproval = @MainActor (
    MacPrivateResponderEnrollmentApprovalRequest,
    @escaping MacPrivateReceiverServiceApprovalCompletion
) -> Void

public struct MacPrivateReceiverServiceConfiguration: Sendable {
    public let connection: MacPrivateReceiverConnectionConfiguration
    public let dependencies: MacPrivateReceiverDependencyConfiguration
    public let firstDecoderGeneration: MacPrivateReceiverDecoderGeneration
    public let maxTrackedFrames: UInt32

    public init(
        connection: MacPrivateReceiverConnectionConfiguration,
        dependencies: MacPrivateReceiverDependencyConfiguration,
        firstDecoderGeneration: MacPrivateReceiverDecoderGeneration,
        maxTrackedFrames: UInt32 = 64
    ) {
        self.connection = connection
        self.dependencies = dependencies
        self.firstDecoderGeneration = firstDecoderGeneration
        self.maxTrackedFrames = maxTrackedFrames
    }
}

public enum MacPrivateReceiverServiceLifecycle: Equatable, Sendable {
    case idle
    case running
    case stopping
    case stopped
}

public enum MacPrivateReceiverServiceCommandResult: Equatable, Sendable {
    case applied
    case unchanged
    /// A stopped service owns one terminal lifetime and cannot be started again.
    case terminal
}

public struct MacPrivateReceiverInputFrame: Equatable {
    public let context: MacPrivateSessionControlWireContext
    public let event: InputEvent

    public init(context: MacPrivateSessionControlWireContext, event: InputEvent) {
        self.context = context
        self.event = event
    }
}

public enum MacPrivateReceiverServiceRoutingFailure: Error, Equatable, Sendable {
    case ownerUnavailable(MacPrivateSessionControlWireContext)
    case staleContext(
        current: MacPrivateSessionControlWireContext,
        received: MacPrivateSessionControlWireContext
    )
    case sessionNotReady(MacPrivateSessionControlWireContext)
    case ownerClosing(MacPrivateSessionControlWireContext)
    case invalidInputFlags(UInt8)
    case invalidInputLength(Int)
    case invalidInputPayload
    case invalidAdmittedFrame
    case malformedHeartbeat
}

/// Typed, value-only output from the service boundary. No event exposes a socket, decoder, view,
/// closure or mutable owner object.
public enum MacPrivateReceiverServiceEvent: Equatable {
    case lifecycleChanged(MacPrivateReceiverServiceLifecycle)
    case connection(MacPrivateReceiverConnectionEvent)
    case mediaOwnerCreated(MacPrivateSessionControlWireContext)
    case mediaOwnerReleased(MacPrivateSessionControlWireContext)
    case mediaControl(
        MacPrivateSessionControlWireContext,
        MacPrivateReceiverMediaOwnerOutcome
    )
    case mediaFrame(
        MacPrivateSessionControlWireContext,
        MacPrivateReceiverMediaOwnerOutcome
    )
    case mediaControlFailed(MacPrivateReceiverMediaControlFailure)
    case routingRejected(MacPrivateReceiverServiceRoutingFailure)
    case inputAccepted(MacPrivateReceiverInputFrame)
    case otherControl(MacPrivateReceiverTaggedOtherControl)
    case presentationChanged(MacPrivateReceiverDashboardPresentation)
}

public struct MacPrivateReceiverServiceCallbacks {
    public var onEvent: @MainActor (MacPrivateReceiverServiceEvent) -> Void
    public var onInput: @MainActor (MacPrivateReceiverInputFrame) -> Void
    public var onPresentation: @MainActor (MacPrivateReceiverDashboardPresentation) -> Void

    public init(
        onEvent: @escaping @MainActor (MacPrivateReceiverServiceEvent) -> Void = { _ in },
        onInput: @escaping @MainActor (MacPrivateReceiverInputFrame) -> Void = { _ in },
        onPresentation: @escaping @MainActor (
            MacPrivateReceiverDashboardPresentation
        ) -> Void = { _ in }
    ) {
        self.onEvent = onEvent
        self.onInput = onInput
        self.onPresentation = onPresentation
    }
}

@MainActor
protocol MacPrivateReceiverConnectionDriving: AnyObject {
    func start()
    /// Thread-neutral because concrete drivers only enqueue onto their serial transport owner.
    nonisolated func stop(completion: (() -> Void)?)
    func wirelessEndpointAvailable(_ generation: PortableListenerEndpointGeneration)
    func wirelessEndpointChanged(_ generation: PortableListenerEndpointGeneration)
    func wirelessEndpointUnavailable(_ generation: PortableListenerEndpointGeneration)
    func streamingStarted(context: MacPrivateSessionControlWireContext)
    func requestKeyframe(
        context: MacPrivateSessionControlWireContext,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    )
    func release(
        context: MacPrivateSessionControlWireContext,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    )
    func sendPong(
        context: MacPrivateSessionControlWireContext,
        sequence: UInt64,
        t0: UInt64?,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    )
    func sendInput(
        context: MacPrivateSessionControlWireContext,
        event: InputEvent,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    )
    func sendInputReset(
        context: MacPrivateSessionControlWireContext,
        reason: String,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    )
    /// Sends canonical authenticated Session CONTROL Bye and reports the actual socket write
    /// completion. Owner release must happen only after this receipt.
    func sendPeerClose(
        context: MacPrivateSessionControlWireContext,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    )
}

extension MacPrivateReceiverConnectionDriving {
    func requestKeyframe(
        context _: MacPrivateSessionControlWireContext,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    ) {
        completion?(.failedClosed)
    }

    func sendPong(
        context _: MacPrivateSessionControlWireContext,
        sequence _: UInt64,
        t0 _: UInt64?,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    ) {
        completion?(.failedClosed)
    }

    func sendInput(
        context _: MacPrivateSessionControlWireContext,
        event _: InputEvent,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    ) {
        completion?(.failedClosed)
    }

    func sendInputReset(
        context _: MacPrivateSessionControlWireContext,
        reason _: String,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    ) {
        completion?(.failedClosed)
    }

    func sendPeerClose(
        context _: MacPrivateSessionControlWireContext,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    ) {
        completion?(.failedClosed)
    }
}

extension MacPrivateReceiverConnectionRuntime: MacPrivateReceiverConnectionDriving {}

struct MacPrivateReceiverConnectionRuntimeFactory {
    typealias Builder = @MainActor (
        MacPrivateReceiverConnectionCallbacks
    ) throws -> any MacPrivateReceiverConnectionDriving

    let build: Builder

    init(_ build: @escaping Builder) {
        self.build = build
    }

    static func system(
        configuration: MacPrivateReceiverConnectionConfiguration,
        dependencies: MacPrivateReceiverConnectionDependencies
    ) -> Self {
        Self { callbacks in
            try MacPrivateReceiverConnectionRuntime(
                configuration: configuration,
                dependencies: dependencies,
                callbacks: callbacks
            )
        }
    }
}
