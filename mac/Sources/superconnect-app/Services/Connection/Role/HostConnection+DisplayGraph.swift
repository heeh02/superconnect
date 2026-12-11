import Combine
import Foundation
import SuperconnectCore
import SuperconnectMacPlatform
import SuperconnectProducer

/// Keeps the exact detached generation alive until its producer and transport are explicitly
/// drained. A topology restore failure retains the virtual display/token, but it must not abandon
/// those running resources while asking the coordinator to retry the restore.
enum HostTerminalTeardown {
    static func perform<Resources>(
        resources: Resources,
        restore: () -> Bool,
        drain: (Resources, @escaping () -> Void) -> Void,
        destroy: @escaping (@escaping (Bool) -> Void) -> Void,
        completion: @escaping (ConnectionDisconnectOutcome) -> Void
    ) {
        let restored = restore()
        drain(resources) {
            guard restored else {
                completion(.restorePending)
                return
            }
            destroy { destroyed in
                completion(destroyed ? .complete : .restorePending)
            }
        }
    }
}

extension HostConnection {
    var displayGraphMutationPublisher: AnyPublisher<DisplayGraphMutationRequest, Never>? {
        let participantID = displayGraphParticipant.id
        return displayGraph.publisher
            .filter { $0.participantID == participantID }
            .eraseToAnyPublisher()
    }

    var displayGraphParticipantID: UUID? { displayGraphParticipant.id }
    var hasPendingDisplayGraphMutation: Bool { displayGraphParticipant.hasPendingMutation }
    var hasRetainedPrimaryTopology: Bool { displayGraph.hasRetainedTopologyAuthority }

    /// Retires one network/media generation while preserving the virtual display. Recovery can bind
    /// a fresh producer/input generation without mutating the process-global display graph.
    func detachSessionPreservingDisplay() -> (producer: Producer?, transport: TcpTransport?) {
        telemetryRuntime.resetSessionObservation()
        return (sourcePipeline.detachSessionMediaPreservingDisplay(), sessionRuntime.teardown())
    }

    func stopOffQueue(
        producer: Producer?, transport: TcpTransport?, completion: (() -> Void)? = nil
    ) {
        resourceDrainBarrier.enqueue(
            dispatch: { [lifeQ] work in lifeQ.async(execute: work) }
        ) { [lifeQ] transactionDone in
            HostResourceDrain.perform(
                stop: { done in
                    guard let producer else { done(); return }
                    Task { await producer.stop(); done() }
                },
                afterStop: { transport?.stop() },
                completionQueue: lifeQ
            ) {
                completion?()
                transactionDone()
            }
        }
    }

    func disconnectAsync(completion: @escaping (ConnectionDisconnectOutcome) -> Void) {
        lifeQ.async {
            self.recoveryRuntime.disconnect()
            self.opticalEvidenceSessionLease?.terminateForDisallowedTransition(.manualDisconnect)
            self.running = false
            self.generation += 1
            self.telemetryRuntime.stopTimer()
            if self.guardRetained {
                DisplayModeGuard.shared.release()
                self.guardRetained = false
            }
            self.stateSubject.send(.idle)
            self.destroyTerminalPipeline(completion: completion)
        }
    }

    /// Terminal/manual teardown sequence. It first detaches capture and waits for the producer and
    /// transport to drain; only then can the serialized graph operation release the virtual display.
    /// A failed physical restore keeps both VD and authority alive for this same method to retry.
    func destroyTerminalPipeline(
        completion: @escaping (ConnectionDisconnectOutcome) -> Void
    ) {
        let resources = detachSessionPreservingDisplay()
        // Restore the app-scoped main-display transaction immediately; producer draining is allowed
        // to outlive the bounded app-termination deadline, but topology repair is not deferred behind it.
        HostTerminalTeardown.perform(
            resources: resources,
            restore: { self.sourcePipeline.restoreBeforeDisplayDestruction() },
            drain: { resources, drained in
                self.stopOffQueue(
                    producer: resources.producer,
                    transport: resources.transport,
                    completion: drained
                )
            },
            destroy: { destroyed in
                self.sourcePipeline.destroyDetachedDisplay { didDestroy in
                    self.lifeQ.async {
                        if didDestroy { self.displayGraphParticipant.close() }
                        destroyed(didDestroy)
                    }
                }
            },
            completion: completion
        )
    }
}
