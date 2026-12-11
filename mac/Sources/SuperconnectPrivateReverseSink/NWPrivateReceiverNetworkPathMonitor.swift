import Foundation
import Network

/// Thin Network.framework adapter. Every `NWPathMonitor` delivery receives a fresh observation
/// identity; route descriptions and interface/address strings are intentionally never compared.
final class NWPrivateReceiverNetworkPathMonitor:
    MacPrivateReceiverNetworkPathMonitoring {
    private let queue: DispatchQueue
    private let monitor: NWPathMonitor
    private let lock = NSLock()
    private var handler: ((MacPrivateReceiverNetworkPathObservation) -> Void)?
    private var started = false
    private var cancelled = false
    /// Zero is the exhausted sentinel and is never delivered.
    private var nextObservationSequence: UInt64 = 1

    init(queue: DispatchQueue, monitor: NWPathMonitor = NWPathMonitor()) {
        self.queue = queue
        self.monitor = monitor
    }

    func start(handler: @escaping (MacPrivateReceiverNetworkPathObservation) -> Void) {
        lock.lock()
        guard !started, !cancelled else {
            lock.unlock()
            return
        }
        started = true
        self.handler = handler
        monitor.pathUpdateHandler = { [weak self] path in self?.receive(path) }
        monitor.start(queue: queue)
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            return
        }
        cancelled = true
        handler = nil
        monitor.pathUpdateHandler = nil
        monitor.cancel()
        lock.unlock()
    }

    private func receive(_ path: NWPath) {
        lock.lock()
        guard !cancelled, nextObservationSequence != 0, let handler else {
            lock.unlock()
            return
        }
        let sequence = nextObservationSequence
        nextObservationSequence = sequence == UInt64.max ? 0 : sequence + 1
        let observation = MacPrivateReceiverNetworkPathObservation(
            sequence: sequence,
            viability: path.status == .satisfied ? .viable : .unavailable
        )
        lock.unlock()
        handler(observation)
    }
}
