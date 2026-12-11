import Foundation
import Network

public struct IPadDiscoveredReceiver: Hashable, Sendable {
    public let name: String
    public let endpoint: NWEndpoint
}

/// Source-side Bonjour owner. It exposes endpoints only; TXT metadata is never read or trusted.
public final class IPadSourceReceiverDiscovery: @unchecked Sendable {
    private let queue = DispatchQueue(label: "superconnect.ipad.source-discovery")
    private let handlerLock = NSLock()
    private var browser: NWBrowser?
    private var updateHandler: (@Sendable ([IPadDiscoveredReceiver]) -> Void)?
    private var pathAvailabilityHandler: (@Sendable (Bool) -> Void)?
    private var latestPathAvailability: Bool?

    public var onUpdate: (@Sendable ([IPadDiscoveredReceiver]) -> Void)? {
        get { withHandler { updateHandler } }
        set { withHandler { updateHandler = newValue } }
    }

    public var onPathAvailability: (@Sendable (Bool) -> Void)? {
        get { withHandler { pathAvailabilityHandler } }
        set { withHandler { pathAvailabilityHandler = newValue } }
    }

    public var pathAvailability: Bool? {
        withHandler { latestPathAvailability }
    }

    deinit { browser?.cancel() }

    public func start() {
        guard browser == nil else { return }
        let created = NWBrowser(for: .bonjour(type: "_superconnect._tcp", domain: nil), using: .tcp)
        created.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            let available: Bool
            switch state {
            case .ready:
                available = true
            case .waiting(_), .failed(_):
                available = false
            case .setup, .cancelled:
                return
            @unknown default:
                return
            }
            let handler = withHandler {
                latestPathAvailability = available
                return pathAvailabilityHandler
            }
            handler?(available)
        }
        created.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            let receivers = results.compactMap { result -> IPadDiscoveredReceiver? in
                guard case let .service(name, _, _, _) = result.endpoint else { return nil }
                return .init(name: name, endpoint: result.endpoint)
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            withHandler { updateHandler }?(receivers)
        }
        browser = created
        created.start(queue: queue)
    }

    public func cancel() {
        browser?.cancel()
        browser = nil
        let handler = withHandler {
            latestPathAvailability = nil
            return updateHandler
        }
        handler?([])
    }

    private func withHandler<T>(_ body: () -> T) -> T {
        handlerLock.lock()
        defer { handlerLock.unlock() }
        return body()
    }
}
