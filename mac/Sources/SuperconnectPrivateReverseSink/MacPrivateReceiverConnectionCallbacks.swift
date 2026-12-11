import Foundation
import SuperconnectCore

enum MacPrivateReceiverObservedSessionEvent {
    case capabilityCommitted
    case cachedCredentialAuthenticationFailed(PortableSessionIdentity)
    case ready
    case streaming
    case closed
    case fatal(PortableSessionFatalReason)
}

final class MacPrivateReceiverConnectionCallbackBridge {
    weak var runtime: MacPrivateReceiverConnectionRuntime?

    func transportEvent(_ event: MacReceiverTransportEvent) {
        runtime?.handleTransportEventOwned(event)
    }

    func wireFrame(owner: MacReceiverTransportOwnerID, frame: MacReceiverWireFrame) {
        _ = runtime?.handleWireFrameOwned(owner: owner, frame: frame)
    }

    func rawBytes(
        owner: MacReceiverTransportOwnerID,
        generation: MacReceiverWireGeneration,
        data: Data
    ) {
        runtime?.handleRawBytesOwned(owner: owner, generation: generation, data: data)
    }

    func sessionEvent(
        context: MacPrivateSessionControlWireContext,
        event: MacPrivateReceiverObservedSessionEvent
    ) {
        runtime?.handleSessionEvent(context: context, event: event)
    }
}

final class MacPrivateReceiverOwnerSessionObserver: MacPrivateResponderSessionObserving {
    private let context: MacPrivateSessionControlWireContext
    private let bridge: MacPrivateReceiverConnectionCallbackBridge

    init(
        context: MacPrivateSessionControlWireContext,
        bridge: MacPrivateReceiverConnectionCallbackBridge
    ) {
        self.context = context
        self.bridge = bridge
    }

    func sessionReady(generation: PortableSessionGeneration) {
        guard generation == context.sessionGeneration else { return }
        bridge.sessionEvent(context: context, event: .ready)
    }

    func cachedCredentialAuthenticationFailed(
        generation: PortableSessionGeneration,
        peer: PortableSessionIdentity
    ) {
        guard generation == context.sessionGeneration else { return }
        bridge.sessionEvent(
            context: context,
            event: .cachedCredentialAuthenticationFailed(peer)
        )
    }

    func capabilitiesCommitted(generation: PortableSessionGeneration) {
        guard generation == context.sessionGeneration else { return }
        bridge.sessionEvent(context: context, event: .capabilityCommitted)
    }

    func sessionStreaming(generation: PortableSessionGeneration) {
        guard generation == context.sessionGeneration else { return }
        bridge.sessionEvent(context: context, event: .streaming)
    }

    func sessionClosed(generation: PortableSessionGeneration) {
        guard generation == context.sessionGeneration else { return }
        bridge.sessionEvent(context: context, event: .closed)
    }

    func sessionFatal(
        generation: PortableSessionGeneration,
        reason: PortableSessionFatalReason
    ) {
        guard generation == context.sessionGeneration else { return }
        bridge.sessionEvent(context: context, event: .fatal(reason))
    }
}
