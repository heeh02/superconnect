import Foundation
import SuperconnectCore

/// Stable product-composition proof that the native Mac effect driver is linked and that
/// the Rust recovery ABI it executes is available. The active HostConnection seam calls
/// this marker before it creates the driver, so it cannot become an unreferenced sentinel.
@inline(never)
@_cdecl("sc_mac_connection_recovery_driver_active_marker")
public func scMacConnectionRecoveryDriverActiveMarker() -> UInt32 {
    PortableConnectionRecoveryRuntime.hasActiveABI ? 1 : 0
}

/// Executes Rust connection-recovery effects with Mac-native resources. All reducer calls
/// are delivered onto the HostConnection lifecycle queue supplied by `dispatch`.
final class MacConnectionRecoveryDriver {
    struct Hooks {
        let dispatch: (@escaping () -> Void) -> Void
        let openSession: (TunnelTarget, UInt64, PortableConnectionRoute) -> Void
        let cancelAttempt: (UInt64) -> Void
        let closeSession: (UInt64) -> Void
        let recovering: (PortableConnectionRecoveryReason) -> Void
        let connected: (UInt64) -> Void
        let terminal: (PortableConnectionTerminalReason, AppError?) -> Void
        let invalidateRouteCache: () -> Void
        let log: (String) -> Void
    }

    private let runtime: PortableConnectionRecoveryRuntime
    private let source: ConnectionRecoverySource
    private let clock: RetryClock
    private let hooks: Hooks
    private let pathObserver: ConnectionPathObserving?
    private var pathGeneration: UInt64 = 0
    private var nextEndpointID: UInt64
    private var endpointByID: [UInt64: Endpoint] = [:]
    private var discoveryTasks: [UInt64: Task<Void, Never>] = [:]
    private var dialTasks: [UInt64: Task<Void, Never>] = [:]
    private var timerTasks: [UInt64: Task<Void, Never>] = [:]
    private var currentDiscovery: UInt64?
    private(set) var activeAttempt: UInt64?
    private(set) var activeSession: UInt64?
    private var terminalOverride: AppError?
    private var live = false

    init(
        source: ConnectionRecoverySource,
        clock: RetryClock,
        pathObserverFactory: ConnectionPathObserverFactory = { NWConnectionPathObserver() },
        firstRequestID: UInt64 = UInt64.random(in: 1...UInt64.max),
        firstEndpointID: UInt64 = UInt64.random(in: 1...UInt64.max),
        hooks: Hooks
    ) throws {
        runtime = try PortableConnectionRecoveryRuntime(firstRequestID: firstRequestID)
        self.source = source
        self.clock = clock
        self.hooks = hooks
        pathObserver = source.isWireless ? pathObserverFactory() : nil
        nextEndpointID = firstEndpointID == 0 ? 1 : firstEndpointID
    }

    deinit { cancelLocalWork() }

    func start() {
        guard !live else { return }
        live = true
        apply(.start)
        if let pathObserver {
            pathObserver.start { [weak self] status in
                guard let self else { return }
                self.hooks.dispatch { [weak self] in self?.observePath(status) }
            }
        } else {
            observePath(.available(defaultRouteReady: true))
        }
    }

    func disconnect() {
        guard live else { cancelLocalWork(); return }
        apply(.userDisconnected)
        live = false
        cancelLocalWork()
    }

    func dialSucceeded(_ attemptID: UInt64) {
        guard live, activeAttempt == attemptID else { return }
        apply(.dialSucceeded(attemptID: attemptID))
    }

    func connectionFailed(
        _ failure: PortableConnectionFailure,
        appError: AppError? = nil
    ) {
        guard live else { return }
        terminalOverride = appError
        if let session = activeSession {
            apply(.connectionLost(sessionGeneration: session, failure: failure))
        } else if let attempt = activeAttempt {
            dialTasks.removeValue(forKey: attempt)?.cancel()
            activeAttempt = nil
            hooks.cancelAttempt(attempt)
            apply(.dialFailed(attemptID: attempt, failure: failure))
        }
    }

    func heartbeatExpired() {
        guard live, let session = activeSession else { return }
        apply(.heartbeatExpired(sessionGeneration: session))
    }

    private func observePath(_ status: ConnectionPathStatus) {
        guard live else { return }
        hooks.invalidateRouteCache()
        pathGeneration = pathGeneration == UInt64.max ? 1 : pathGeneration + 1
        if activeSession != nil {
            connectionFailed(status == .unavailable ? .pathLost : .addressChanged)
        }
        let state: PortableConnectionPathState
        switch status {
        case .unavailable: state = .unavailable
        case .available(let defaultReady):
            state = .available(defaultRouteReady: defaultReady)
        }
        apply(.pathChanged(generation: pathGeneration, state: state))
    }

    private func apply(_ event: PortableConnectionRecoveryEvent) {
        guard live || event == .userDisconnected else { return }
        do {
            for effect in try runtime.apply(event) { execute(effect) }
        } catch {
            hooks.log("Rust connection recovery ABI failure: \(error)")
            live = false
            cancelLocalWork()
            hooks.terminal(.identifierSpaceExhausted, .connectionFailed)
        }
    }

    private func execute(_ effect: PortableConnectionRecoveryEffect) {
        switch effect {
        case .refreshDiscovery(let generation): refreshDiscovery(generation)
        case .waitForPath: hooks.recovering(.pathUnavailable)
        case .dial(let attempt, let endpoint, let route): dial(attempt, endpoint, route)
        case .cancelAttempt(let attempt): cancelAttempt(attempt)
        case .armTimer(let token, _, let delay): armTimer(token, delay)
        case .cancelTimer(let token): cancelTimer(token)
        case .closeSession(let session):
            activeSession = nil
            hooks.closeSession(session)
        case .notifyRecovering(let reason): hooks.recovering(reason)
        case .notifyConnected(let session):
            activeAttempt = nil
            activeSession = session
            terminalOverride = nil
            hooks.connected(session)
        case .notifyTerminal(let reason):
            let error = terminalOverride
            terminalOverride = nil
            live = false
            cancelLocalWork()
            hooks.terminal(reason, error)
        }
    }

    private func refreshDiscovery(_ generation: UInt64) {
        currentDiscovery = generation
        endpointByID.removeAll(keepingCapacity: true)
        discoveryTasks.values.forEach { $0.cancel() }
        discoveryTasks.removeAll(keepingCapacity: true)
        let source = self.source
        discoveryTasks[generation] = Task { [weak self] in
            let endpoint = await source.refreshEndpoint()
            guard !Task.isCancelled, let self else { return }
            self.hooks.dispatch { [weak self] in
                guard let self, self.live, self.currentDiscovery == generation else { return }
                self.discoveryTasks[generation] = nil
                guard let endpoint else {
                    self.apply(.discoveryUnavailable(generation: generation))
                    return
                }
                let endpointID = self.reserveEndpointID()
                self.endpointByID[endpointID] = endpoint
                self.apply(.endpointObserved(generation: generation, endpointID: endpointID))
            }
        }
    }

    private func dial(
        _ attemptID: UInt64,
        _ endpointID: UInt64,
        _ route: PortableConnectionRoute
    ) {
        guard let endpoint = endpointByID[endpointID] else {
            apply(.dialFailed(attemptID: attemptID, failure: .addressChanged))
            return
        }
        activeAttempt = attemptID
        apply(.dialStarted(attemptID: attemptID))
        let source = self.source
        dialTasks[attemptID] = Task { [weak self] in
            let result = await source.openEndpoint(endpoint)
            guard !Task.isCancelled, let self else { return }
            self.hooks.dispatch { [weak self] in
                guard let self, self.live, self.activeAttempt == attemptID else { return }
                self.dialTasks[attemptID] = nil
                switch result {
                case .ready(let target): self.hooks.openSession(target, attemptID, route)
                case .unavailable(let error):
                    if error == .hdcNotFound {
                        self.terminalOverride = error
                        self.apply(.dialFailed(attemptID: attemptID, failure: .protocolIncompatible))
                    } else {
                        self.apply(.dialFailed(attemptID: attemptID, failure: .networkUnreachable))
                    }
                }
            }
        }
    }

    private func cancelAttempt(_ attemptID: UInt64) {
        dialTasks.removeValue(forKey: attemptID)?.cancel()
        if activeAttempt == attemptID { activeAttempt = nil }
        hooks.cancelAttempt(attemptID)
    }

    private func armTimer(_ token: UInt64, _ delayMs: UInt64) {
        timerTasks.removeValue(forKey: token)?.cancel()
        let clock = self.clock
        timerTasks[token] = Task { [weak self] in
            await clock.sleep(for: Double(delayMs) / 1_000)
            guard !Task.isCancelled, let self else { return }
            self.hooks.dispatch { [weak self] in
                guard let self, self.live, self.timerTasks.removeValue(forKey: token) != nil else { return }
                self.apply(.timerFired(token: token))
            }
        }
    }

    private func cancelTimer(_ token: UInt64) {
        timerTasks.removeValue(forKey: token)?.cancel()
    }

    private func reserveEndpointID() -> UInt64 {
        let value = nextEndpointID
        nextEndpointID = nextEndpointID == UInt64.max ? 1 : nextEndpointID + 1
        return value
    }

    private func cancelLocalWork() {
        pathObserver?.cancel()
        discoveryTasks.values.forEach { $0.cancel() }
        dialTasks.values.forEach { $0.cancel() }
        timerTasks.values.forEach { $0.cancel() }
        discoveryTasks.removeAll()
        dialTasks.removeAll()
        timerTasks.removeAll()
        currentDiscovery = nil
        activeAttempt = nil
        activeSession = nil
    }
}
