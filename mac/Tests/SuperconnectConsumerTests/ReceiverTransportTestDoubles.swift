import Foundation
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

final class FakeReceiverTransportSocket: ReceiverTransportSocket {
    private let queue: DispatchQueue
    private(set) var callbacks: ReceiverTransportSocketCallbacks?
    private(set) var sent: [Data] = []
    private(set) var closeCount = 0
    var onStart: (() -> Void)?
    var autoCompleteSends = true
    var nextSendError: String?
    private var pendingSendCompletions = [(String?) -> Void]()

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    func start(callbacks: ReceiverTransportSocketCallbacks) {
        self.callbacks = callbacks
        onStart?()
    }

    func send(_ data: Data, completion: @escaping (String?) -> Void) {
        sent.append(data)
        guard autoCompleteSends else {
            pendingSendCompletions.append(completion)
            return
        }
        let error = nextSendError
        nextSendError = nil
        completion(error)
    }

    func completeNextSend(error: String? = nil) {
        guard !pendingSendCompletions.isEmpty else { return }
        pendingSendCompletions.removeFirst()(error)
    }

    func close() {
        closeCount += 1
        callbacks?.closed(nil)
    }

    func reportReady() {
        queue.async { [weak self] in self?.callbacks?.ready() }
    }

    func reportReceived(_ data: Data) {
        queue.async { [weak self] in self?.callbacks?.received(data) }
    }

    func reportClosed(_ message: String? = nil) {
        queue.async { [weak self] in self?.callbacks?.closed(message) }
    }
}

final class FakeReceiverTransportSocketDriver: ReceiverTransportSocketDriving {
    private struct Listener {
        let request: ReceiverTransportListenerRequest
        let callbacks: ReceiverTransportListenerCallbacks
    }

    private let queue: DispatchQueue
    private var listeners: [MacReceiverTransportRoute: Listener] = [:]
    private(set) var sockets: [FakeReceiverTransportSocket] = []
    private(set) var stoppedAllCount = 0
    var onSocketCreated: ((FakeReceiverTransportSocket) -> Void)?

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    func startListener(
        _ request: ReceiverTransportListenerRequest,
        callbacks: ReceiverTransportListenerCallbacks
    ) {
        listeners[request.route] = Listener(request: request, callbacks: callbacks)
    }

    func stopListener(route: MacReceiverTransportRoute, attemptID: PortableListenerAttemptID) {
        guard listeners[route]?.request.attemptID == attemptID else { return }
        listeners.removeValue(forKey: route)
    }

    func stopAll() {
        stoppedAllCount += 1
        listeners.removeAll()
    }

    func reportListenerReady(route: MacReceiverTransportRoute, port: UInt16 = 42_424) {
        queue.async { [weak self] in
            guard let listener = self?.listeners[route] else { return }
            listener.callbacks.ready(listener.request, port)
        }
    }

    func reportListenerFailure(route: MacReceiverTransportRoute, message: String = "bind") {
        queue.async { [weak self] in
            guard let listener = self?.listeners.removeValue(forKey: route) else { return }
            listener.callbacks.failed(listener.request, message)
        }
    }

    func accept(route: MacReceiverTransportRoute) -> FakeReceiverTransportSocket {
        let socket = FakeReceiverTransportSocket(queue: queue)
        onSocketCreated?(socket)
        queue.async { [weak self, socket] in
            guard let self, let listener = self.listeners[route] else {
                socket.close()
                return
            }
            self.sockets.append(socket)
            listener.callbacks.accepted(listener.request, socket)
        }
        return socket
    }

    func listenerAttempt(_ route: MacReceiverTransportRoute) -> PortableListenerAttemptID? {
        listeners[route]?.request.attemptID
    }
}

final class FakeReceiverTransportTimerDriver: ReceiverTransportTimerDriving {
    private let queue: DispatchQueue
    private var timers: [ReceiverTransportTimerKey: () -> Void] = [:]
    private(set) var cancelled: [ReceiverTransportTimerKey] = []

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    func arm(key: ReceiverTransportTimerKey, delayMs: UInt64, fired: @escaping () -> Void) {
        precondition(delayMs > 0)
        precondition(timers[key] == nil)
        timers[key] = fired
    }

    func cancel(key: ReceiverTransportTimerKey) {
        if timers.removeValue(forKey: key) != nil { cancelled.append(key) }
    }

    func cancelAll() {
        cancelled.append(contentsOf: timers.keys)
        timers.removeAll()
    }

    func admissionKeys() -> [ReceiverTransportTimerKey] {
        timers.keys.filter {
            if case .admission = $0 { return true }
            return false
        }
    }

    func keys() -> [ReceiverTransportTimerKey] { Array(timers.keys) }

    func fire(_ key: ReceiverTransportTimerKey) {
        queue.async { [weak self] in
            guard let fired = self?.timers.removeValue(forKey: key) else { return }
            fired()
        }
    }
}
