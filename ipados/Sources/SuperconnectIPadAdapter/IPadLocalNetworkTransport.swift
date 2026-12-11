import Foundation
import Network

/// Byte transport only. Authentication, record protection and framing stay in the Rust core.
public final class IPadLocalNetworkTransport: IPadByteTransport, @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let maximumRead = 64 * 1024
    private let handlerLock = NSLock()
    private var bytesHandler: (@Sendable (Data) -> Void)?
    private var stateHandler: (@Sendable (IPadTransportState) -> Void)?
    private var receiving = false

    public var onBytes: (@Sendable (Data) -> Void)? {
        get { withHandlers { bytesHandler } }
        set { withHandlers { bytesHandler = newValue } }
    }

    public var onState: (@Sendable (IPadTransportState) -> Void)? {
        get { withHandlers { stateHandler } }
        set { withHandlers { stateHandler = newValue } }
    }

    public init(endpoint: NWEndpoint) {
        let parameters = NWParameters.tcp
        parameters.prohibitExpensivePaths = false
        connection = NWConnection(to: endpoint, using: parameters)
        queue = DispatchQueue(label: "superconnect.ipad.transport")
    }

    public convenience init(host: NWEndpoint.Host, port: NWEndpoint.Port) {
        self.init(endpoint: .hostPort(host: host, port: port))
    }

    init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    deinit { connection.cancel() }

    public func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .ready = state, !receiving {
                receiving = true
                receiveNext()
            }
            withHandlers { stateHandler }?(Self.state(state))
        }
        connection.start(queue: queue)
    }

    public func send(_ bytes: Data, completion: @escaping @Sendable (Bool) -> Void) {
        connection.send(content: bytes, completion: .contentProcessed { completion($0 == nil) })
    }

    public func cancel() {
        connection.cancel()
    }

    private func receiveNext() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: maximumRead) {
            [weak self] bytes, _, complete, error in
            guard let self else { return }
            if let bytes, !bytes.isEmpty { withHandlers { bytesHandler }?(bytes) }
            if error == nil, !complete { receiveNext(); return }
            receiving = false
            if let error { withHandlers { stateHandler }?(.failed(String(describing: error))) }
            connection.cancel()
        }
    }

    private func withHandlers<T>(_ body: () -> T) -> T {
        handlerLock.lock()
        defer { handlerLock.unlock() }
        return body()
    }

    private static func state(_ value: NWConnection.State) -> IPadTransportState {
        switch value {
        case .ready: .ready
        case .failed(let error): .failed(String(describing: error))
        case .cancelled: .cancelled
        default: .other
        }
    }
}
