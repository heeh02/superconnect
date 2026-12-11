import Foundation
import SuperconnectCore

/// Owns the Rust recovery driver and its attempt identity. HostConnection supplies lifecycle
/// effects, but cannot mutate the driver's generation or retain a stale attempt itself.
final class HostConnectionRecoveryRuntime: @unchecked Sendable {
    struct Hooks {
        let dispatchLife: (@escaping () -> Void) -> Void
        let openSession: (TunnelTarget, UInt64, PortableConnectionRoute) -> Void
        let cancelAttempt: (UInt64) -> Void
        let closeSession: () -> Void
        let recovering: (PortableConnectionRecoveryReason) -> Void
        let connected: () -> Void
        let terminal: (PortableConnectionTerminalReason, AppError?) -> Void
        let diag: (String) -> Void
    }

    private let retryClock: RetryClock
    private let pathObserverFactory: ConnectionPathObserverFactory
    private var hooks: Hooks?
    private var driver: MacConnectionRecoveryDriver?
    private(set) var attemptID: UInt64?
    private(set) var usesWirelessPath = false

    init(retryClock: RetryClock, pathObserverFactory: @escaping ConnectionPathObserverFactory) {
        self.retryClock = retryClock
        self.pathObserverFactory = pathObserverFactory
    }

    func configure(hooks: Hooks) { self.hooks = hooks }

    func start(source: ConnectionRecoverySource) throws {
        precondition(scMacConnectionRecoveryDriverActiveMarker() == 1,
                     "Rust connection-recovery ABI version mismatch")
        usesWirelessPath = source.isWireless
        guard let hooks else { preconditionFailure("recovery hooks missing") }
        let driver = try MacConnectionRecoveryDriver(
            source: source,
            clock: retryClock,
            pathObserverFactory: pathObserverFactory,
            hooks: MacConnectionRecoveryDriver.Hooks(
                dispatch: hooks.dispatchLife,
                openSession: { [weak self] target, attempt, route in
                    self?.attemptID = attempt
                    self?.hooks?.openSession(target, attempt, route)
                },
                cancelAttempt: { [weak self] attempt in
                    self?.hooks?.cancelAttempt(attempt)
                    if self?.attemptID == attempt { self?.attemptID = nil }
                },
                closeSession: { [weak self] _ in
                    self?.hooks?.closeSession()
                    self?.attemptID = nil
                },
                recovering: { [weak self] reason in self?.hooks?.recovering(reason) },
                connected: { [weak self] _ in
                    self?.hooks?.connected()
                    self?.attemptID = nil
                },
                terminal: { [weak self] reason, error in
                    self?.hooks?.terminal(reason, error)
                    self?.attemptID = nil
                },
                invalidateRouteCache: { TcpTransport.invalidatePhysicalInterfaceCache() },
                log: hooks.diag))
        self.driver = driver
        driver.start()
    }

    func disconnect() {
        driver?.disconnect()
        driver = nil
        attemptID = nil
    }

    var isActive: Bool { driver != nil }

    func accepts(_ attempt: UInt64) -> Bool {
        driver?.activeAttempt == attempt
    }

    func rejectInvalidTarget() {
        driver?.connectionFailed(.protocolIncompatible, appError: .tunnelFailed)
    }

    func dialSucceeded() -> Bool {
        guard let driver, let attemptID else { return false }
        driver.dialSucceeded(attemptID)
        return true
    }

    func heartbeatExpired() -> Bool {
        guard let driver else { return false }
        driver.heartbeatExpired()
        return true
    }

    func connectionClosed() -> Bool {
        guard let driver else { return false }
        driver.connectionFailed(.networkDown)
        return true
    }

    func connectionFailed(message: String) -> Bool {
        guard let driver else { return false }
        if message.contains("pairing_rejected") {
            driver.connectionFailed(.authenticationRejected, appError: .pairingRejected)
        } else if message.contains("session_busy") {
            driver.connectionFailed(.protocolIncompatible, appError: .alreadyConnectedElsewhere)
        } else if message.contains("auth_failed") || message.contains("auth_required") {
            driver.connectionFailed(.authenticationRejected, appError: .authFailed)
        } else if message.contains("connect timeout") {
            driver.connectionFailed(.timeout)
        } else if message.contains("protocol") || message.contains("role_negotiation_failed") {
            driver.connectionFailed(.protocolIncompatible)
        } else {
            driver.connectionFailed(.networkDown)
        }
        return true
    }
}
