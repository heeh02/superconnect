import Foundation
import Network

/// Network.framework is an observation driver only. Every callback advances the path
/// generation: Wi-Fi A→B can keep the same `en0` name, so interface-name signatures are unsafe.
final class NWConnectionPathObserver: ConnectionPathObserving {
    private let queue = DispatchQueue(label: "superconnect.connection.path")
    private var monitor: NWPathMonitor?

    func start(_ handler: @escaping (ConnectionPathStatus) -> Void) {
        queue.async { [weak self] in
            guard let self, self.monitor == nil else { return }
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                if path.status == .satisfied {
                    handler(.available(defaultRouteReady: true))
                } else {
                    handler(.unavailable)
                }
            }
            self.monitor = monitor
            monitor.start(queue: self.queue)
        }
    }

    func cancel() {
        queue.async { [weak self] in
            self?.monitor?.cancel()
            self?.monitor = nil
        }
    }
}
