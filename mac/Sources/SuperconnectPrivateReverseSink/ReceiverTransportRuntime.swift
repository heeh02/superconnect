import Foundation
import SuperconnectCore

final class ReceiverTransportClientRecord {
    let owner: MacReceiverTransportOwnerID
    let route: MacReceiverTransportRoute
    let socket: ReceiverTransportSocket
    let wireGeneration: MacReceiverWireGeneration
    var wireIngress: ReceiverWireIngressDecoder?
    var wireIngressAnnounced = false
    var phase: MacReceiverTransportClientPhase = .pending
    var ready = false
    var closing = false

    init(
        owner: MacReceiverTransportOwnerID,
        route: MacReceiverTransportRoute,
        socket: ReceiverTransportSocket,
        wireGeneration: MacReceiverWireGeneration,
        wireIngress: ReceiverWireIngressDecoder?
    ) {
        self.owner = owner
        self.route = route
        self.socket = socket
        self.wireGeneration = wireGeneration
        self.wireIngress = wireIngress
    }
}

enum ReceiverWireIngressMode {
    /// Production mode: the socket owns bytes only. The owner/session coordinator supplies the
    /// canonical Rust secure connection and is the only code allowed to open a record.
    case secureRaw
    /// Compatibility mode retained for the transport-only validator tests. It is never selected
    /// by MacPrivateReceiverConnectionRuntime or a public production initializer.
    case legacyDecoded
    case compatibilityRaw
}

/// Mac private receiver TCP transport driven by the portable Rust listener and admission reducers.
/// All reducer handles, platform drivers, client records and callbacks have exactly one serial owner.
/// Network readiness creates a pending owner only; callers must explicitly report authentication
/// success before Rust can return a `.claim` effect and make that owner active.
public final class MacReceiverTransportRuntime {
    let configuration: MacReceiverTransportConfiguration
    let callbacks: MacReceiverTransportCallbacks
    let ownerQueue: DispatchQueue
    let ownerQueueKey: DispatchSpecificKey<UInt8>
    let socketDriver: ReceiverTransportSocketDriving
    let timerDriver: ReceiverTransportTimerDriving
    let wireIngressMode: ReceiverWireIngressMode
    var listenerRuntime: PortableListenerLifecycleRuntime?
    var admissionRuntime: PortableAdmissionRuntime?
    var listenerSnapshot: PortableListenerLifecycleSnapshot
    var admissionSnapshot: PortableAdmissionSnapshot
    var clients: [MacReceiverTransportOwnerID: ReceiverTransportClientRecord] = [:]
    var nextOwnerID: UInt64
    var failedClosed = false

    public convenience init(
        configuration: MacReceiverTransportConfiguration,
        callbacks: MacReceiverTransportCallbacks = .init()
    ) throws {
        try self.init(
            configuration: configuration,
            callbacks: callbacks,
            socketDriverFactory: NWReceiverTransportSocketDriver.init(queue:),
            timerDriverFactory: DispatchReceiverTransportTimerDriver.init(queue:),
            wireIngressMode: .secureRaw
        )
    }

    init(
        configuration: MacReceiverTransportConfiguration,
        callbacks: MacReceiverTransportCallbacks,
        socketDriverFactory: (DispatchQueue) -> ReceiverTransportSocketDriving,
        timerDriverFactory: (DispatchQueue) -> ReceiverTransportTimerDriving,
        wireIngressMode: ReceiverWireIngressMode = .legacyDecoded
    ) throws {
        guard PortableListenerLifecycleRuntime.usesPortableCore,
              PortableAdmissionRuntime.usesPortableCore else {
            throw MacReceiverTransportFailure.portableCoreUnavailable(
                "receiver transport requires the active Rust listener and admission ABIs"
            )
        }
        let lifecycleConfiguration = try PortableListenerLifecycleConfiguration(
            wiredEnabled: configuration.wired != nil,
            retryDelaysMs: configuration.retryDelaysMs,
            firstOperationID: configuration.firstOperationID
        )
        let admissionConfiguration = try PortableAdmissionConfiguration(
            maxPending: configuration.maximumPendingClients
        )
        do {
            let listenerRuntime = try PortableListenerLifecycleRuntime(
                configuration: lifecycleConfiguration
            )
            let admissionRuntime = try PortableAdmissionRuntime(configuration: admissionConfiguration)
            let ownerQueue = DispatchQueue(label: "sc.mac.receiver.transport.owner")
            let ownerQueueKey = DispatchSpecificKey<UInt8>()
            self.configuration = configuration
            self.callbacks = callbacks
            self.ownerQueue = ownerQueue
            self.ownerQueueKey = ownerQueueKey
            self.socketDriver = socketDriverFactory(ownerQueue)
            self.timerDriver = timerDriverFactory(ownerQueue)
            self.wireIngressMode = wireIngressMode
            self.listenerRuntime = listenerRuntime
            self.admissionRuntime = admissionRuntime
            self.listenerSnapshot = try listenerRuntime.snapshot()
            self.admissionSnapshot = try admissionRuntime.snapshot()
            self.nextOwnerID = configuration.firstOwnerID
            ownerQueue.setSpecific(key: ownerQueueKey, value: 1)
        } catch let failure as MacReceiverTransportFailure {
            throw failure
        } catch {
            throw Self.portableFailure(error)
        }
    }

    deinit {
        let cleanup = {
            self.shutdownOwned(notify: false)
            self.listenerRuntime = nil
            self.admissionRuntime = nil
        }
        if DispatchQueue.getSpecific(key: ownerQueueKey) != nil {
            cleanup()
        } else {
            ownerQueue.sync(execute: cleanup)
        }
    }

    public func start() {
        enqueue { runtime in runtime.applyListenerOwned(.appStarted) }
    }

    public func stop(completion: (() -> Void)? = nil) {
        enqueue { runtime in
            runtime.stopOwned()
            completion?()
        }
    }

    public func wirelessEndpointAvailable(_ generation: PortableListenerEndpointGeneration) {
        enqueue { runtime in
            guard runtime.configuration.wireless != nil else { return }
            runtime.applyListenerOwned(.wirelessEndpointAvailable(generation))
        }
    }

    public func wirelessEndpointChanged(_ generation: PortableListenerEndpointGeneration) {
        enqueue { runtime in
            guard runtime.configuration.wireless != nil else { return }
            runtime.applyListenerOwned(.wirelessEndpointChanged(generation))
        }
    }

    public func wirelessEndpointUnavailable(_ generation: PortableListenerEndpointGeneration) {
        enqueue { runtime in
            guard runtime.configuration.wireless != nil else { return }
            runtime.applyListenerOwned(.wirelessEndpointUnavailable(generation))
        }
    }

    public func pairingPrompted(
        for owner: MacReceiverTransportOwnerID,
        completion: ((MacReceiverTransportCommandResult) -> Void)? = nil
    ) {
        enqueue { runtime in
            guard !runtime.failedClosed else { completion?(.failedClosed); return }
            guard let client = runtime.clients[owner] else {
                completion?(.ownerUnavailable)
                return
            }
            guard client.phase == .pending, !client.closing else {
                completion?(.invalidPhase)
                return
            }
            let applied = runtime.applyAdmissionOwned(.pairingPrompt(owner: owner.portable))
            if applied {
                runtime.callbacks.onEvent(.clientPairingPrompted(owner: owner))
            }
            completion?(applied ? .applied : .failedClosed)
        }
    }

    public func authenticationCompleted(
        for owner: MacReceiverTransportOwnerID,
        completion: ((MacReceiverTransportCommandResult) -> Void)? = nil
    ) {
        enqueue { runtime in
            guard !runtime.failedClosed else { completion?(.failedClosed); return }
            guard let client = runtime.clients[owner] else {
                completion?(.ownerUnavailable)
                return
            }
            guard client.phase == .pending, !client.closing else {
                completion?(.invalidPhase)
                return
            }
            let applied = runtime.applyAdmissionOwned(.authenticated(owner: owner.portable))
            completion?(applied ? .applied : .failedClosed)
        }
    }

    public func release(
        owner: MacReceiverTransportOwnerID,
        completion: ((MacReceiverTransportCommandResult) -> Void)? = nil
    ) {
        enqueue { runtime in
            guard !runtime.failedClosed else { completion?(.failedClosed); return }
            guard runtime.clients[owner] != nil else {
                completion?(.ownerUnavailable)
                return
            }
            let applied = runtime.releaseClientOwned(owner: owner, socketAlreadyClosed: false)
            completion?(applied ? .applied : .failedClosed)
        }
    }

    public func send(_ data: Data, to owner: MacReceiverTransportOwnerID) {
        enqueue { runtime in runtime.sendOwned(data, to: owner, completion: nil) }
    }

    func send(
        _ data: Data,
        to owner: MacReceiverTransportOwnerID,
        completion: @escaping (MacReceiverTransportOwnerID, MacReceiverTransportSendResult) -> Void
    ) {
        enqueue { runtime in runtime.sendOwned(data, to: owner, completion: completion) }
    }

    public func snapshot(completion: @escaping (MacReceiverTransportSnapshot) -> Void) {
        enqueue { runtime in completion(runtime.snapshotOwned()) }
    }

    func enqueue(_ work: @escaping (MacReceiverTransportRuntime) -> Void) {
        ownerQueue.async { [weak self] in
            guard let self else { return }
            work(self)
        }
    }

    func snapshotOwned() -> MacReceiverTransportSnapshot {
        dispatchPrecondition(condition: .onQueue(ownerQueue))
        return MacReceiverTransportSnapshot(
            listener: listenerSnapshot,
            admission: admissionSnapshot,
            clients: clients.mapValues(\.phase),
            wireGenerations: clients.mapValues(\.wireGeneration),
            failedClosed: failedClosed
        )
    }

    func waitUntilIdleForTesting() {
        guard DispatchQueue.getSpecific(key: ownerQueueKey) == nil else { return }
        ownerQueue.sync {}
    }

    private static func portableFailure(_ error: Error) -> MacReceiverTransportFailure {
        if !PortableListenerLifecycleRuntime.usesPortableCore || !PortableAdmissionRuntime.usesPortableCore {
            return .portableCoreUnavailable(String(describing: error))
        }
        return .invariantViolation(String(describing: error))
    }
}
