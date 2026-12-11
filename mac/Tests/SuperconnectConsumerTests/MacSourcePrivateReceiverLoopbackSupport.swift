import Foundation
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

enum LoopbackWireDirection: Equatable {
    case sourceToReceiver
    case receiverToSource
}

struct LoopbackWireTerminal: Equatable {
    let identifier: UInt64
    let direction: LoopbackWireDirection
    let outcome: TransportLocalSendOutcome
    let completionCount: Int
    let record: Data
}

/// Ordered, record-aware in-memory byte stream. Delivery is deliberately asynchronous so the real
/// initiator and responder Session locks cannot re-enter each other through a test transport.
final class OrderedMemoryDuplex {
    private let wireQueue = DispatchQueue(label: "sc.test.mac.source-receiver.loopback")
    private let lock = NSLock()
    private weak var source: LoopbackSourceTransport?
    private weak var receiver: LoopbackReceiverSocket?
    private var nextIdentifier: UInt64 = 1
    private var storage = [LoopbackWireTerminal]()

    func bind(source: LoopbackSourceTransport) {
        lock.withLock { self.source = source }
    }

    func bind(receiver: LoopbackReceiverSocket) {
        lock.withLock { self.receiver = receiver }
    }

    func startSource() {
        wireQueue.async { [weak self] in self?.source?.deliver(state: .ready) }
    }

    func stopSource() {
        wireQueue.async { [weak self] in
            guard let self else { return }
            let endpoints = self.lock.withLock { (self.source, self.receiver) }
            endpoints.0?.deliver(state: .cancelled)
            // A real full-duplex TCP close is also observed by the peer. Keeping the receiver open
            // here strands its pending owner after the record-capable source correctly fails closed.
            endpoints.1?.peerClosed("source transport cancelled")
        }
    }

    func sendFromSource(
        parts: [Data],
        completion: ((TransportLocalSendOutcome) -> Void)?
    ) {
        let nonEmpty = parts.filter { !$0.isEmpty }
        let record = nonEmpty.reduce(into: Data()) { $0.append($1) }
        let identifier = allocateIdentifier()
        wireQueue.async { [weak self] in
            guard let self else { return }
            let receiver = self.lock.withLock { self.receiver }
            let outcome: TransportLocalSendOutcome = receiver == nil ? .cancelled : .submitted
            if let receiver {
                for part in nonEmpty { receiver.deliverFromSource(part) }
            }
            self.finish(identifier, .sourceToReceiver, outcome, record)
            completion?(outcome)
        }
    }

    func sendFromReceiver(_ record: Data, completion: @escaping (String?) -> Void) {
        let identifier = allocateIdentifier()
        wireQueue.async { [weak self] in
            guard let self else { return }
            let source = self.lock.withLock { self.source }
            let outcome: TransportLocalSendOutcome = source == nil ? .cancelled : .submitted
            source?.deliver(bytes: record)
            self.finish(identifier, .receiverToSource, outcome, record)
            completion(outcome == .submitted ? nil : "source unavailable")
        }
    }

    func waitUntilIdle() { wireQueue.sync {} }

    var terminals: [LoopbackWireTerminal] { lock.withLock { storage } }

    private func allocateIdentifier() -> UInt64 {
        lock.withLock {
            let value = nextIdentifier
            nextIdentifier += 1
            return value
        }
    }

    private func finish(
        _ identifier: UInt64,
        _ direction: LoopbackWireDirection,
        _ outcome: TransportLocalSendOutcome,
        _ record: Data
    ) {
        lock.withLock {
            storage.append(.init(
                identifier: identifier,
                direction: direction,
                outcome: outcome,
                completionCount: 1,
                record: record
            ))
        }
    }
}

final class LoopbackSourceTransport: Transport {
    var onReceive: ((Data) -> Void)?
    var onStateChange: ((TransportState) -> Void)?
    let link: OrderedMemoryDuplex

    init(link: OrderedMemoryDuplex) {
        self.link = link
        link.bind(source: self)
    }

    func start() { link.startSource() }
    func stop() { link.stopSource() }
    func send(_ data: Data) { link.sendFromSource(parts: [data], completion: nil) }
    func send(_ data: Data, completion: (() -> Void)?) {
        link.sendFromSource(parts: [data]) { _ in completion?() }
    }
    func send(parts: [Data], completion: (() -> Void)?) {
        link.sendFromSource(parts: parts) { _ in completion?() }
    }
    func sendLogicalMessage(
        parts: [Data],
        localCompletion: ((TransportLocalSendOutcome) -> Void)?
    ) {
        link.sendFromSource(parts: parts, completion: localCompletion)
    }

    fileprivate func deliver(bytes: Data) { onReceive?(bytes) }
    fileprivate func deliver(state: TransportState) { onStateChange?(state) }
}

final class LoopbackReceiverSocket: ReceiverTransportSocket {
    private let receiverQueue: DispatchQueue
    private weak var link: OrderedMemoryDuplex?
    private var callbacks: ReceiverTransportSocketCallbacks?
    private var closed = false
    private(set) var closeCount = 0

    init(receiverQueue: DispatchQueue, link: OrderedMemoryDuplex?) {
        self.receiverQueue = receiverQueue
        self.link = link
        link?.bind(receiver: self)
    }

    func start(callbacks: ReceiverTransportSocketCallbacks) {
        self.callbacks = callbacks
        callbacks.ready()
    }

    func send(_ data: Data, completion: @escaping (String?) -> Void) {
        guard !closed, let link else { completion("receiver closed"); return }
        link.sendFromReceiver(data, completion: completion)
    }

    func close() {
        guard !closed else { return }
        closed = true
        closeCount += 1
        callbacks?.closed(nil)
    }

    func deliverFromSource(_ bytes: Data) {
        receiverQueue.async { [weak self] in
            guard let self, !self.closed else { return }
            self.callbacks?.received(bytes)
        }
    }

    func injectFromSource(_ bytes: Data) { deliverFromSource(bytes) }

    func peerClosed(_ message: String? = nil) {
        receiverQueue.async { [weak self] in
            guard let self, !self.closed else { return }
            self.closed = true
            self.callbacks?.closed(message)
        }
    }

    /// Simulates an already-enqueued OS callback after the old socket owner has been retired.
    func injectLateFromRetiredSource(_ bytes: Data) {
        receiverQueue.async { [weak self] in self?.callbacks?.received(bytes) }
    }
}

final class LoopbackReceiverSocketDriver: ReceiverTransportSocketDriving {
    private struct Listener {
        let request: ReceiverTransportListenerRequest
        let callbacks: ReceiverTransportListenerCallbacks
    }

    private let queue: DispatchQueue
    private var listeners = [MacReceiverTransportRoute: Listener]()

    init(queue: DispatchQueue) { self.queue = queue }

    func startListener(
        _ request: ReceiverTransportListenerRequest,
        callbacks: ReceiverTransportListenerCallbacks
    ) {
        listeners[request.route] = .init(request: request, callbacks: callbacks)
    }

    func stopListener(route: MacReceiverTransportRoute, attemptID: PortableListenerAttemptID) {
        guard listeners[route]?.request.attemptID == attemptID else { return }
        listeners[route] = nil
    }

    func stopAll() { listeners.removeAll() }

    func reportReady(route: MacReceiverTransportRoute, port: UInt16 = 43_210) {
        queue.async { [weak self] in
            guard let listener = self?.listeners[route] else { return }
            listener.callbacks.ready(listener.request, port)
        }
    }

    func accept(
        route: MacReceiverTransportRoute,
        link: OrderedMemoryDuplex? = nil
    ) -> LoopbackReceiverSocket {
        let socket = LoopbackReceiverSocket(receiverQueue: queue, link: link)
        queue.async { [weak self, socket] in
            guard let listener = self?.listeners[route] else { socket.close(); return }
            listener.callbacks.accepted(listener.request, socket)
        }
        return socket
    }
}

final class LoopbackReceiverTimerDriver: ReceiverTransportTimerDriving {
    private var timers = [ReceiverTransportTimerKey: () -> Void]()

    init(queue: DispatchQueue) {}

    func arm(key: ReceiverTransportTimerKey, delayMs: UInt64, fired: @escaping () -> Void) {
        timers[key] = fired
    }

    func cancel(key: ReceiverTransportTimerKey) { timers[key] = nil }
    func cancelAll() { timers.removeAll() }
}

enum LoopbackReceiverAction {
    case connection(MacPrivateReceiverConnectionEvent)
    case control(MacPrivateReceiverPostReadyControl)
    case frame(MacPrivateReceiverAdmittedFrame)
}

final class LoopbackReceiverJournal {
    private let lock = NSLock()
    private var storage = [LoopbackReceiverAction]()

    func append(_ action: LoopbackReceiverAction) { lock.withLock { storage.append(action) } }
    var actions: [LoopbackReceiverAction] { lock.withLock { storage } }
}

final class LoopbackCount {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.withLock { value += 1 } }
    var current: Int { lock.withLock { value } }
}

final class LoopbackLocalOutcomeRecorder {
    private let lock = NSLock()
    private var storage = [TransportLocalSendOutcome]()
    func append(_ value: TransportLocalSendOutcome) { lock.withLock { storage.append(value) } }
    var values: [TransportLocalSendOutcome] { lock.withLock { storage } }
}

enum LoopbackEncodedRecordLedgerError: Error {
    case allocationRejected(PortableMediaAllocation)
}

/// Test composition of the same Rust media-ledger contract used by the source product router.
/// Encoded bytes remain outside the ledger; only one ticket and one local-route terminal enter it.
final class LoopbackEncodedRecordLedger {
    private let lock = NSLock()
    private let runtime: PortableMediaLedgerRuntime
    let generation: UInt64
    private var settlementStorage = [PortableMediaTerminalResult]()

    init(generation: UInt64) throws {
        self.generation = generation
        runtime = try PortableMediaLedgerRuntime(maxPending: 16, generation: generation)
    }

    func record(
        sourceFrameID: UInt64,
        encodedBytes: Int,
        encodedAt: UInt64
    ) throws -> PortableMediaTicket {
        try lock.withLock {
            let allocation = try runtime.recordEncoded(
                generation: generation,
                sourceFrameID: sourceFrameID,
                encodedBytes: UInt64(encodedBytes),
                encodedAt: encodedAt
            )
            guard case .pending(let ticket) = allocation else {
                throw LoopbackEncodedRecordLedgerError.allocationRejected(allocation)
            }
            return ticket
        }
    }

    func settle(_ ticket: PortableMediaTicket, outcome: TransportLocalSendOutcome) {
        lock.withLock {
            let terminal: PortableMediaTerminal
            switch outcome {
            case .submitted: terminal = .reliableSubmitted
            case .failed: terminal = .dropped(.routeUnavailable)
            case .cancelled: terminal = .dropped(.disconnected)
            }
            if let result = try? runtime.recordTerminal(terminal, ticket: ticket) {
                settlementStorage.append(result)
            }
        }
    }

    func snapshot() throws -> PortableMediaLedgerSnapshot {
        try lock.withLock { try runtime.snapshot() }
    }

    var settlements: [PortableMediaTerminalResult] {
        lock.withLock { settlementStorage }
    }
}

final class LoopbackMessages {
    private let lock = NSLock()
    private var storage = [String]()
    func append(_ value: String) { lock.withLock { storage.append(value) } }
    var values: [String] { lock.withLock { storage } }
}

final class LoopbackValueBox<Value> {
    private let lock = NSLock()
    private var storage: Value?
    func set(_ value: Value) { lock.withLock { storage = value } }
    var value: Value? { lock.withLock { storage } }
}

private extension NSLock {
    func withLock<T>(_ work: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try work()
    }
}
