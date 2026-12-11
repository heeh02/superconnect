import Foundation
import Network
import SuperconnectCore

struct ReceiverTransportListenerRequest: Equatable {
    let route: MacReceiverTransportRoute
    let endpointGeneration: PortableListenerEndpointGeneration?
    let attemptID: PortableListenerAttemptID
    let binding: MacReceiverListenerConfiguration
}

struct ReceiverTransportListenerCallbacks {
    let ready: (ReceiverTransportListenerRequest, UInt16) -> Void
    let failed: (ReceiverTransportListenerRequest, String) -> Void
    let accepted: (ReceiverTransportListenerRequest, ReceiverTransportSocket) -> Void
}

struct ReceiverTransportSocketCallbacks {
    let ready: () -> Void
    let received: (Data) -> Void
    let closed: (String?) -> Void
}

protocol ReceiverTransportSocket: AnyObject {
    func start(callbacks: ReceiverTransportSocketCallbacks)
    func send(_ data: Data, completion: @escaping (String?) -> Void)
    func close()
}

protocol ReceiverTransportSocketDriving: AnyObject {
    func startListener(
        _ request: ReceiverTransportListenerRequest,
        callbacks: ReceiverTransportListenerCallbacks
    )
    func stopListener(route: MacReceiverTransportRoute, attemptID: PortableListenerAttemptID)
    func stopAll()
}

/// Network.framework owns bytes and readiness only. Listener selection, retries, capacity and
/// connection ownership are all supplied by Rust effects through `MacReceiverTransportRuntime`.
enum MacReceiverBonjourContract {
    static let serviceName = "Superconnect Mac"
    static let serviceType = "_superconnect._tcp"
}

final class NWReceiverTransportSocketDriver: ReceiverTransportSocketDriving {
    private struct ListenerRecord {
        let request: ReceiverTransportListenerRequest
        let listener: NWListener
    }

    private let queue: DispatchQueue
    private var listeners: [MacReceiverTransportRoute: ListenerRecord] = [:]

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    func startListener(
        _ request: ReceiverTransportListenerRequest,
        callbacks: ReceiverTransportListenerCallbacks
    ) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard listeners[request.route] == nil else {
            callbacks.failed(request, "socket driver received overlapping start")
            return
        }
        do {
            let parameters = NWParameters.tcp
            if request.binding.networkScope == .automatic {
                parameters.requiredInterfaceType = request.route == .wireless
                    ? .wifi
                    : .wiredEthernet
            }
            let listener: NWListener
            if request.binding.port == 0 {
                listener = try NWListener(using: parameters)
            } else {
                guard let port = NWEndpoint.Port(rawValue: request.binding.port) else {
                    callbacks.failed(request, "invalid listener port")
                    return
                }
                listener = try NWListener(using: parameters, on: port)
            }
            if request.route == .wireless {
                // Network.framework owns registration and teardown with the listener. The
                // transport only publishes after this listener reaches ready, and cancellation
                // below withdraws the advertisement with the same listener lifetime.
                listener.service = NWListener.Service(
                    name: MacReceiverBonjourContract.serviceName,
                    type: MacReceiverBonjourContract.serviceType
                )
            }
            let record = ListenerRecord(request: request, listener: listener)
            listeners[request.route] = record
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener,
                      self.isCurrent(request: request, listener: listener) else { return }
                switch state {
                case .ready:
                    callbacks.ready(request, listener.port?.rawValue ?? 0)
                case .failed(let error):
                    self.listeners.removeValue(forKey: request.route)
                    callbacks.failed(request, String(describing: error))
                case .cancelled:
                    self.listeners.removeValue(forKey: request.route)
                    callbacks.failed(request, "listener cancelled unexpectedly")
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self, weak listener] connection in
                guard let self, let listener,
                      self.isCurrent(request: request, listener: listener) else {
                    connection.cancel()
                    return
                }
                callbacks.accepted(
                    request,
                    NWReceiverTransportSocket(connection: connection, queue: self.queue)
                )
            }
            listener.start(queue: queue)
        } catch {
            callbacks.failed(request, String(describing: error))
        }
    }

    func stopListener(route: MacReceiverTransportRoute, attemptID: PortableListenerAttemptID) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let current = listeners[route], current.request.attemptID == attemptID else { return }
        listeners.removeValue(forKey: route)
        current.listener.stateUpdateHandler = nil
        current.listener.newConnectionHandler = nil
        current.listener.cancel()
    }

    func stopAll() {
        dispatchPrecondition(condition: .onQueue(queue))
        let current = Array(listeners.values)
        listeners.removeAll()
        for record in current {
            record.listener.stateUpdateHandler = nil
            record.listener.newConnectionHandler = nil
            record.listener.cancel()
        }
    }

    private func isCurrent(request: ReceiverTransportListenerRequest, listener: NWListener) -> Bool {
        guard let current = listeners[request.route] else { return false }
        return current.request == request && current.listener === listener
    }
}

private final class NWReceiverTransportSocket: ReceiverTransportSocket {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private var callbacks: ReceiverTransportSocketCallbacks?
    private var closed = false

    init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    func start(callbacks: ReceiverTransportSocketCallbacks) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard self.callbacks == nil, !closed else {
            callbacks.closed("socket start rejected")
            return
        }
        self.callbacks = callbacks
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.callbacks?.ready()
                self.receiveNext()
            case .failed(let error):
                self.finish(String(describing: error))
            case .cancelled:
                self.finish(nil)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    func send(_ data: Data, completion: @escaping (String?) -> Void) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !closed else {
            completion("connection is closed")
            return
        }
        connection.send(content: data, completion: .contentProcessed { error in
            completion(error.map(String.init(describing:)))
        })
    }

    func close() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !closed else { return }
        connection.cancel()
        if callbacks == nil { closed = true }
    }

    private func receiveNext() {
        guard !closed else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) {
            [weak self] data, _, complete, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.callbacks?.received(data) }
            if let error {
                self.finish(String(describing: error))
            } else if complete {
                self.finish(nil)
            } else {
                self.receiveNext()
            }
        }
    }

    private func finish(_ message: String?) {
        guard !closed else { return }
        closed = true
        connection.stateUpdateHandler = nil
        let callback = callbacks?.closed
        callbacks = nil
        callback?(message)
    }
}
