import Foundation
import Network

public enum IPadReceiverListenerState: Equatable, Sendable {
    case stopped
    case waiting(String)
    case ready(UInt16)
    case failed(String)
}

/// Receiver-only local-network boundary. Authentication and admission remain mandatory downstream.
public final class IPadReceiverListener: @unchecked Sendable {
    public typealias AcceptHandler = @Sendable (IPadLocalNetworkTransport) -> Void

    private let queue = DispatchQueue(label: "superconnect.ipad.receiver-listener")
    private let lock = NSLock()
    private let peerID: String
    private let serviceName: String
    private let accept: AcceptHandler
    private let lifecycle: IPadCanonicalListenerLifecycle
    private var listener: NWListener?
    private var listenerAttempt: UInt64 = 0
    private var listenerPort: UInt16 = 0
    private var retryToken: UInt64 = 0
    private var retryWork: DispatchWorkItem?
    private var lastFailure = "listener unavailable"
    private var stateHandler: (@Sendable (IPadReceiverListenerState) -> Void)?

    public init(peerID: String, serviceName: String, accept: @escaping AcceptHandler) throws {
        guard !peerID.isEmpty, peerID.utf8.count <= 128,
              !serviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw IPadCoreError.malformedFrame
        }
        self.peerID = peerID
        self.serviceName = serviceName
        self.accept = accept
        lifecycle = try IPadCanonicalListenerLifecycle()
    }

    public var onState: (@Sendable (IPadReceiverListenerState) -> Void)? {
        get { withLock { stateHandler } }
        set { withLock { stateHandler = newValue } }
    }

    public func start() {
        queue.async { [weak self] in self?.drive(.appStarted) }
    }

    public func stop() {
        queue.async { [weak self] in self?.drive(.appStopped) }
    }

    private func drive(_ event: IPadCanonicalListenerEvent) {
        dispatchPrecondition(condition: .onQueue(queue))
        do {
            for effect in try lifecycle.apply(event) { execute(effect) }
        } catch {
            failClosed("listener core failure: \(error)")
        }
    }

    private func execute(_ effect: IPadCanonicalListenerEffect) {
        switch effect {
        case .start(let route, let attempt):
            guard route == .wired, listener == nil, listenerAttempt == 0 else {
                failClosed("invalid listener start effect")
                return
            }
            startListener(attemptID: attempt)
        case .stop(let route, let attempt):
            guard route == .wired else { return }
            if listenerAttempt == attempt { cancelListener() }
        case .armTimer(let route, let token, let delayMs):
            guard route == .wired, retryToken == 0 else {
                failClosed("invalid listener timer effect")
                return
            }
            retryToken = token
            let work = DispatchWorkItem { [weak self] in
                guard let self, retryToken == token else { return }
                retryToken = 0
                retryWork = nil
                drive(.timerFired(route: .wired, token: token))
            }
            retryWork = work
            queue.asyncAfter(deadline: .now() + .milliseconds(Int(delayMs)), execute: work)
        case .cancelTimer(let route, let token):
            guard route == .wired, retryToken == token else { return }
            retryWork?.cancel()
            retryWork = nil
            retryToken = 0
        case .status(let status):
            publish(status)
        }
    }

    private func startListener(attemptID: UInt64) {
        do {
            let parameters = NWParameters.tcp
            parameters.prohibitExpensivePaths = false
            let created = try NWListener(using: parameters)
            created.newConnectionLimit = 1
            created.service = NWListener.Service(
                name: serviceName,
                type: "_superconnect._tcp",
                txtRecord: NWTXTRecord(["pid": peerID])
            )
            created.stateUpdateHandler = { [weak self, weak created] state in
                guard let self, let created, listener === created,
                      listenerAttempt == attemptID else { return }
                switch state {
                case .ready:
                    guard let port = created.port?.rawValue, port != 0 else {
                        bindFailed(attemptID, reason: "listener returned no port")
                        return
                    }
                    listenerPort = port
                    drive(.bindSucceeded(route: .wired, attemptID: attemptID))
                case .waiting(let error):
                    bindFailed(attemptID, reason: String(describing: error))
                case .failed(let error):
                    bindFailed(attemptID, reason: String(describing: error))
                case .cancelled:
                    break
                case .setup: break
                @unknown default:
                    bindFailed(attemptID, reason: "unknown listener state")
                }
            }
            created.newConnectionHandler = { [weak self, weak created] connection in
                guard let self, let created, listener === created else {
                    connection.cancel()
                    return
                }
                accept(IPadLocalNetworkTransport(connection: connection, queue: queue))
            }
            listener = created
            listenerAttempt = attemptID
            created.start(queue: queue)
        } catch {
            lastFailure = String(describing: error)
            queue.async { [weak self] in
                self?.drive(.bindFailed(route: .wired, attemptID: attemptID))
            }
        }
    }

    private func bindFailed(_ attemptID: UInt64, reason: String) {
        guard listenerAttempt == attemptID else { return }
        lastFailure = reason
        cancelListener()
        drive(.bindFailed(route: .wired, attemptID: attemptID))
    }

    private func cancelListener() {
        let current = listener
        listener = nil
        listenerAttempt = 0
        listenerPort = 0
        current?.stateUpdateHandler = nil
        current?.newConnectionHandler = nil
        current?.cancel()
    }

    private func publish(_ status: IPadCanonicalListenerStatus) {
        switch status {
        case .binding:
            publish(.waiting("binding local receiver"))
        case .listening:
            guard listenerPort != 0 else {
                failClosed("listener core accepted an unavailable port")
                return
            }
            publish(.ready(listenerPort))
        case .retryScheduled(_, _, let delayMs, _):
            publish(.waiting("\(lastFailure); retry in \(delayMs) ms"))
        case .appStopped, .routeStopped(.wired):
            publish(.stopped)
        case .identifierSpaceExhausted(.wired):
            failClosed("listener retry identifier space exhausted")
        case .appStarted, .endpointUnavailable, .routeStopped(.wireless),
             .identifierSpaceExhausted(.wireless):
            break
        }
    }

    private func failClosed(_ message: String) {
        retryWork?.cancel()
        retryWork = nil
        retryToken = 0
        cancelListener()
        publish(.failed(message))
    }

    private func publish(_ value: IPadReceiverListenerState) {
        withLock { stateHandler }?(value)
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
