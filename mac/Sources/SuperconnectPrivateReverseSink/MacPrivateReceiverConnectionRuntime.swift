import Foundation
import SuperconnectCore

struct MacPrivateReceiverConnectionRecord {
    let context: MacPrivateSessionControlWireContext
    let coordinator: MacPrivateResponderSessionCoordinator
    let outbound: MacPrivateResponderOwnerTransportAdapter
    let capability: any MacPrivateResponderCapabilityNegotiating
    var transportPhase: MacReceiverTransportClientPhase = .pending
    var wireIngressReleased = false
    var streamingStarted = false
    var pendingRawBytes = Data()
    var awaitingEffects = false
}

/// Non-GUI owner registry composing the real private receiver transport with one independent
/// responder Session per accepted wire generation. Every mutation runs on the transport ownerQueue.
public final class MacPrivateReceiverConnectionRuntime {
    private let configuration: MacPrivateReceiverConnectionConfiguration
    private let dependencies: MacPrivateReceiverConnectionDependencies
    let callbacks: MacPrivateReceiverConnectionCallbacks
    private let bridge: MacPrivateReceiverConnectionCallbackBridge
    let transport: MacReceiverTransportRuntime
    var records = [MacReceiverTransportOwnerID: MacPrivateReceiverConnectionRecord]()
    var nextSessionGenerationRaw: UInt64

    public convenience init(
        configuration: MacPrivateReceiverConnectionConfiguration,
        dependencies: MacPrivateReceiverConnectionDependencies,
        callbacks: MacPrivateReceiverConnectionCallbacks = .init()
    ) throws {
        try self.init(
            configuration: configuration,
            dependencies: dependencies,
            callbacks: callbacks,
            socketDriverFactory: NWReceiverTransportSocketDriver.init(queue:),
            transportTimerDriverFactory: DispatchReceiverTransportTimerDriver.init(queue:)
        )
    }

    init(
        configuration: MacPrivateReceiverConnectionConfiguration,
        dependencies: MacPrivateReceiverConnectionDependencies,
        callbacks: MacPrivateReceiverConnectionCallbacks,
        socketDriverFactory: (DispatchQueue) -> ReceiverTransportSocketDriving,
        transportTimerDriverFactory: (DispatchQueue) -> ReceiverTransportTimerDriving,
        wireIngressMode: ReceiverWireIngressMode = .secureRaw
    ) throws {
        let bridge = MacPrivateReceiverConnectionCallbackBridge()
        self.configuration = configuration
        self.dependencies = dependencies
        self.callbacks = callbacks
        self.bridge = bridge
        nextSessionGenerationRaw = configuration.firstSessionGeneration.rawValue
        transport = try MacReceiverTransportRuntime(
            configuration: configuration.transport,
            callbacks: .init(
                onEvent: bridge.transportEvent,
                onRawBytes: bridge.rawBytes,
                onWireFrame: bridge.wireFrame
            ),
            socketDriverFactory: socketDriverFactory,
            timerDriverFactory: transportTimerDriverFactory,
            wireIngressMode: wireIngressMode
        )
        bridge.runtime = self
    }

    public func start() { transport.start() }

    public func stop(completion: (() -> Void)? = nil) {
        transport.stop(completion: completion)
    }

    public func wirelessEndpointAvailable(_ generation: PortableListenerEndpointGeneration) {
        transport.wirelessEndpointAvailable(generation)
    }

    public func wirelessEndpointChanged(_ generation: PortableListenerEndpointGeneration) {
        transport.wirelessEndpointChanged(generation)
    }

    public func wirelessEndpointUnavailable(_ generation: PortableListenerEndpointGeneration) {
        transport.wirelessEndpointUnavailable(generation)
    }

    public func release(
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
            runtime.transport.release(owner: context.owner) { result in
                switch result {
                case .applied: completion?(.applied)
                case .ownerUnavailable: completion?(.ownerUnavailable)
                case .invalidPhase: completion?(.staleGeneration)
                case .failedClosed: completion?(.failedClosed)
                }
            }
        }
    }

    /// Applies the first accepted-media fact to exactly the matching Session owner/generation.
    /// Duplicate and stale notifications are ignored before they can reach the Rust reducer.
    public func streamingStarted(context: MacPrivateSessionControlWireContext) {
        performOnOwner { runtime in
            guard var record = runtime.records[context.owner],
                  record.context == context,
                  !record.streamingStarted,
                  record.coordinator.phase() == .ready else { return }
            record.streamingStarted = true
            runtime.records[context.owner] = record
            record.coordinator.streamingStarted()
        }
    }

    /// Sends one reliable recovery request only for the exact live owner/wire/Session identity.
    /// A completion from a retired owner is deliberately inert and cannot affect its replacement.
    public func requestKeyframe(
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
            record.outbound.requestKeyframe { [weak runtime] response in
                runtime?.performOnOwner { current in
                    guard response.generation == context.sessionGeneration,
                          current.records[context.owner]?.context == context else { return }
                    switch response.result {
                    case .success: completion?(.applied)
                    case .failure: completion?(.failedClosed)
                    }
                }
            }
        }
    }

    /// Replies on the exact owner/wire/session generation after the responder Session is Ready.
    /// The adapter seals the canonical CONTROL payload with this Session's record key.
    func sendPong(
        context: MacPrivateSessionControlWireContext,
        sequence: UInt64,
        t0: UInt64?,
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
            record.outbound.sendPong(sequence: sequence, t0: t0) { [weak runtime] result in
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

    /// Sends an authenticated INPUT record only for the exact Ready/Streaming owner.
    func sendInput(
        context: MacPrivateSessionControlWireContext,
        event: InputEvent,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)? = nil
    ) {
        sendOwnerScopedInput(
            context: context,
            operation: { outbound, done in outbound.sendInput(event, completion: done) },
            completion: completion
        )
    }

    /// Sends an authenticated input_reset before the owner is released or input focus is lost.
    func sendInputReset(
        context: MacPrivateSessionControlWireContext,
        reason: String,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)? = nil
    ) {
        sendOwnerScopedInput(
            context: context,
            operation: { outbound, done in
                outbound.sendInputReset(reason: reason, completion: done)
            },
            completion: completion
        )
    }

    public func snapshot(completion: @escaping (MacPrivateReceiverConnectionSnapshot) -> Void) {
        performOnOwner { runtime in completion(runtime.snapshotOwned()) }
    }

    func waitUntilIdleForTesting() {
        // Socket callbacks and Session close effects may each enqueue one more owner task.
        for _ in 0 ..< 4 { transport.waitUntilIdleForTesting() }
    }

    func handleTransportEventOwned(_ event: MacReceiverTransportEvent) {
        dispatchPrecondition(condition: .onQueue(transport.ownerQueue))
        switch event {
        case .listenerStatus(let update):
            MacPrivateReceiverDiagnosticLog.listenerStatus(update.status)
            if let fact = listenerPresentationFactOwned(update) {
                callbacks.onEvent(.listener(fact))
            }
        case .wireIngressOpened(let owner, let generation):
            MacPrivateReceiverDiagnosticLog.event(.ownerOpened)
            openOwnerOwned(owner: owner, wireGeneration: generation)
        case .clientClaimedActive(let owner):
            MacPrivateReceiverDiagnosticLog.event(.ownerActive)
            updatePhaseOwned(owner: owner, phase: .active)
        case .wireIngressReleased(let owner, let generation):
            guard var record = records[owner], record.context.wireGeneration == generation else {
                return
            }
            record.wireIngressReleased = true
            records[owner] = record
        case .pendingClientReleased(let owner):
            MacPrivateReceiverDiagnosticLog.event(.ownerReleased)
            retireOwnerOwned(owner: owner, phase: .pending)
        case .activeClientReleased(let owner):
            MacPrivateReceiverDiagnosticLog.event(.ownerReleased)
            retireOwnerOwned(owner: owner, phase: .active)
        case .wireIngressFailed(let owner, let generation, let failure):
            MacPrivateReceiverDiagnosticLog.event(.ownerFailed)
            guard let record = records[owner], record.context.wireGeneration == generation else {
                return
            }
            callbacks.onEvent(.ownerFailed(record.context, .wireIngress(failure)))
            record.coordinator.transportFailed()
        case .connectionIssue(let owner, let message):
            MacPrivateReceiverDiagnosticLog.event(.ownerFailed)
            guard let record = records[owner] else { return }
            callbacks.onEvent(.ownerFailed(record.context, .connection(message)))
            record.coordinator.transportFailed()
        case .fatalFailure(let failure):
            MacPrivateReceiverDiagnosticLog.event(.transportFatal)
            let current = records.values.sorted {
                $0.context.owner.rawValue < $1.context.owner.rawValue
            }
            records.removeAll()
            callbacks.onEvent(.transportFatal(failure))
            for record in current {
                record.coordinator.release()
                callbacks.onEvent(.ownerReleased(record.context, record.transportPhase))
            }
        case .listenerReady, .listenerIssue, .pendingClientAccepted,
             .clientReady, .clientPairingPrompted, .clientRejected:
            switch event {
            case .listenerReady: MacPrivateReceiverDiagnosticLog.event(.listenerReady)
            case .listenerIssue: MacPrivateReceiverDiagnosticLog.event(.listenerIssue)
            case .pendingClientAccepted: MacPrivateReceiverDiagnosticLog.event(.pendingClient)
            case .clientReady: MacPrivateReceiverDiagnosticLog.event(.clientReady)
            case .clientPairingPrompted: MacPrivateReceiverDiagnosticLog.event(.pairingPrompt)
            case .clientRejected: MacPrivateReceiverDiagnosticLog.event(.ownerFailed)
            default: break
            }
        }
    }

    private func openOwnerOwned(
        owner: MacReceiverTransportOwnerID,
        wireGeneration: MacReceiverWireGeneration
    ) {
        guard records[owner] == nil else { return }
        guard let sessionGeneration = allocateSessionGenerationOwned() else {
            callbacks.onEvent(.ownerRejected(
                owner: owner,
                wireGeneration: wireGeneration,
                reason: .generationExhausted
            ))
            transport.release(owner: owner, completion: nil)
            return
        }
        let context = MacPrivateSessionControlWireContext(
            owner: owner,
            wireGeneration: wireGeneration,
            sessionGeneration: sessionGeneration
        )
        do {
            let adapter = MacPrivateResponderOwnerTransportAdapter(
                runtime: transport,
                context: context
            )
            let admission = MacPrivateResponderAdmissionDriver(
                generation: sessionGeneration,
                owner: owner,
                transport: transport
            )
            let observer = MacPrivateReceiverOwnerSessionObserver(context: context, bridge: bridge)
            let capability = try dependencies.makeCapability(context)
            let session = try MacPrivateResponderSessionDriver(
                configuration: .init(
                    generation: sessionGeneration,
                    firstOperationID: configuration.firstOperationID,
                    localEnrollmentKey: configuration.localEnrollmentKey,
                    side: .responder,
                    mediaRole: configuration.mediaRole,
                    origin: configuration.origin,
                    localIdentity: configuration.localIdentity
                ),
                transport: adapter,
                timer: try dependencies.makeTimer(context),
                credentialStore: try dependencies.makeCredentialStore(context),
                approval: try dependencies.makeApproval(context),
                cryptography: try dependencies.makeCryptography(context),
                admission: admission,
                capability: capability,
                observer: observer
            )
            let coordinator = try MacPrivateResponderSessionCoordinator(
                context: context,
                session: session,
                capability: capability,
                capabilityOutbound: adapter
            )
            records[owner] = .init(
                context: context,
                coordinator: coordinator,
                outbound: adapter,
                capability: capability
            )
            // This callback runs before socket.start. Adapter.open inspects synchronously on the
            // same owner executor, so Session reaches Hello before the first receive can run.
            coordinator.start()
            callbacks.onEvent(.ownerOpened(context))
        } catch {
            callbacks.onEvent(.ownerFailed(
                context,
                .dependencyConstruction(String(describing: error))
            ))
            transport.release(owner: owner, completion: nil)
        }
    }

    private func updatePhaseOwned(
        owner: MacReceiverTransportOwnerID,
        phase: MacReceiverTransportClientPhase
    ) {
        guard var record = records[owner] else { return }
        record.transportPhase = phase
        records[owner] = record
        callbacks.onEvent(.ownerPhaseChanged(record.context, phase))
    }

    private func retireOwnerOwned(
        owner: MacReceiverTransportOwnerID,
        phase: MacReceiverTransportClientPhase
    ) {
        guard let record = records[owner] else { return }
        // Session terminal callbacks still need the exact registry entry as their generation
        // fence. Remove it only after `release()` has synchronously delivered those typed facts.
        record.coordinator.release()
        guard records[owner]?.context == record.context else { return }
        records[owner] = nil
        callbacks.onEvent(.ownerReleased(record.context, phase))
    }

    private func allocateSessionGenerationOwned() -> PortableSessionGeneration? {
        guard let generation = PortableSessionGeneration(rawValue: nextSessionGenerationRaw) else {
            return nil
        }
        nextSessionGenerationRaw = nextSessionGenerationRaw == UInt64.max
            ? 0 : nextSessionGenerationRaw + 1
        return generation
    }

    func performOnOwner(
        _ work: @escaping (MacPrivateReceiverConnectionRuntime) -> Void
    ) {
        if DispatchQueue.getSpecific(key: transport.ownerQueueKey) != nil {
            work(self)
        } else {
            transport.enqueue { [weak self] _ in
                guard let self else { return }
                work(self)
            }
        }
    }

}
