import Foundation
import SuperconnectCore

extension MacPrivateReceiverConnectionRuntime {
    /// Sends the canonical encrypted Session CONTROL Bye for the exact owner. The transport
    /// remains live until the adapter reports the real write completion.
    func sendPeerClose(
        context: MacPrivateSessionControlWireContext,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)? = nil
    ) {
        performOnOwner { runtime in
            guard let record = runtime.records[context.owner] else {
                completion?(.ownerUnavailable)
                return
            }
            guard record.context == context else {
                completion?(.staleGeneration)
                return
            }
            guard !record.wireIngressReleased,
                  record.coordinator.phase() == .ready
                    || record.coordinator.phase() == .streaming else {
                completion?(.failedClosed)
                return
            }
            record.outbound.sendBye { [weak runtime] result in
                runtime?.performOnOwner { current in
                    guard let live = current.records[context.owner], live.context == context else {
                        return
                    }
                    switch result {
                    case .success: completion?(.applied)
                    case .failure: completion?(.failedClosed)
                    }
                }
            }
        }
    }

    func handleSessionEvent(
        context: MacPrivateSessionControlWireContext,
        event: MacPrivateReceiverObservedSessionEvent
    ) {
        performOnOwner { runtime in
            guard runtime.records[context.owner]?.context == context else { return }
            switch event {
            case .capabilityCommitted:
                runtime.callbacks.onEvent(.capabilityCommitted(context))
            case .cachedCredentialAuthenticationFailed(let peer):
                runtime.callbacks.onEvent(.cachedCredentialAuthenticationFailed(.init(
                    context: context,
                    peer: peer
                )))
            case .ready:
                let policy = runtime.records[context.owner]?.capability.peerInputPolicy
                runtime.callbacks.onEvent(.inputPolicyResolved(context, policy))
                runtime.callbacks.onEvent(.sessionReady(context))
            case .streaming: runtime.callbacks.onEvent(.sessionStreaming(context))
            case .closed: break
            case .fatal(let reason):
                runtime.callbacks.onEvent(.ownerFailed(context, .sessionFatal(reason)))
            }
        }
    }

    func listenerPresentationFactOwned(
        _ update: PortableListenerStatusUpdate
    ) -> MacPrivateReceiverListenerPresentationFact? {
        let anotherRouteReady: Bool
        switch update.route {
        case .wired:
            anotherRouteReady = transport.listenerSnapshot.wireless.phase == .listening
        case .wireless:
            anotherRouteReady = transport.listenerSnapshot.wired.phase == .listening
        case nil:
            anotherRouteReady = transport.listenerSnapshot.wired.phase == .listening
                || transport.listenerSnapshot.wireless.phase == .listening
        }
        switch update.status {
        case .appStarted, .binding:
            return .starting
        case .listening:
            return .listening
        case .retryScheduled:
            return .retryScheduled(
                delayMs: UInt32(min(update.delayMs, UInt64(UInt32.max))),
                anotherRouteReady: anotherRouteReady
            )
        case .endpointUnavailable:
            return .rebinding(anotherRouteReady: anotherRouteReady)
        case .identifierSpaceExhausted:
            return .failed
        case .appStopped, .routeStopped:
            return nil
        }
    }

    func snapshotOwned() -> MacPrivateReceiverConnectionSnapshot {
        .init(
            owners: records.mapValues { record in
                .init(
                    context: record.context,
                    transportPhase: record.transportPhase,
                    sessionPhase: record.coordinator.phase(),
                    wireIngressReleased: record.wireIngressReleased
                )
            },
            nextSessionGeneration: PortableSessionGeneration(rawValue: nextSessionGenerationRaw)
        )
    }

    func sendOwnerScopedInput(
        context: MacPrivateSessionControlWireContext,
        operation: @escaping (
            MacPrivateResponderOwnerTransportAdapter,
            @escaping (Result<Void, MacPrivateResponderPlatformError>) -> Void
        ) -> Void,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    ) {
        performOnOwner { runtime in
            guard let record = runtime.records[context.owner] else {
                completion?(.ownerUnavailable)
                return
            }
            guard record.context == context else {
                completion?(.staleGeneration)
                return
            }
            guard !record.wireIngressReleased,
                  record.coordinator.phase() == .ready
                    || record.coordinator.phase() == .streaming else {
                completion?(.failedClosed)
                return
            }
            operation(record.outbound) { [weak runtime] result in
                runtime?.performOnOwner { current in
                    guard let live = current.records[context.owner], live.context == context else {
                        return
                    }
                    switch result {
                    case .success: completion?(.applied)
                    case .failure: completion?(.failedClosed)
                    }
                }
            }
        }
    }
}
