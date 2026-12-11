import Foundation

/// Native resources offered to the universal connection reducer's Mac effect driver.
/// A missing wireless result means "this discovery generation has no endpoint"; callers
/// must never substitute a connect-time snapshot. Wired bridge identifiers remain stable.
struct ConnectionRecoverySource: @unchecked Sendable {
    let isWireless: Bool
    let refreshEndpoint: () async -> Endpoint?
    let openEndpoint: (Endpoint) async -> TunnelReopenResult
}

enum ConnectionPathStatus: Equatable {
    case unavailable
    case available(defaultRouteReady: Bool)
}

protocol ConnectionPathObserving: AnyObject {
    func start(_ handler: @escaping (ConnectionPathStatus) -> Void)
    func cancel()
}

typealias ConnectionPathObserverFactory = () -> ConnectionPathObserving
