import Foundation

public enum IPadResponderState: Equatable, Sendable {
    case connecting
    case authenticating(String)
    case awaitingApproval(String)
    case ready(String)
    case streaming(String)
    case closed
    case failed(String)
}

public struct IPadReceiverScreen: Sendable {
    public let width: UInt32
    public let height: UInt32
    public let scale: Double
    public let maximumRefreshRate: UInt32
}

struct IPadEnrollmentEnvelope {
    var sealed: Data; var salt: Data; var nonce: Data
}

public enum IPadTransportState: Equatable, Sendable {
    case ready
    case failed(String)
    case cancelled
    case other
}

public protocol IPadByteTransport: AnyObject, Sendable {
    var onBytes: (@Sendable (Data) -> Void)? { get set }
    var onState: (@Sendable (IPadTransportState) -> Void)? { get set }
    func start()
    func send(_ bytes: Data, completion: @escaping @Sendable (Bool) -> Void)
    func cancel()
}

public protocol IPadPairSecretStoring: AnyObject, Sendable {
    func pairSecret(for peerID: String) throws -> Data?
    func storePairSecretIfAbsent(_ secret: Data, for peerID: String) throws
}

func ipadResponderText(_ value: ScSessionHelloTextV1) -> String? {
    let count = Int(value.length); guard count > 0, count <= 128 else { return nil }
    return withUnsafeBytes(of: value.bytes) {
        String(bytes: $0.prefix(count), encoding: .utf8)
    }
}

func ipadResponderData<T>(_ value: T) -> Data { withUnsafeBytes(of: value) { Data($0) } }

func ipadResponderCopy<T>(_ source: Data, into value: inout T) {
    withUnsafeMutableBytes(of: &value) { $0.copyBytes(from: source) }
}

func ipadResponderSetText(_ source: String, into value: inout ScSessionHelloTextV1) {
    let bytes = Data(source.utf8); precondition(!bytes.isEmpty && bytes.count <= 128)
    value.length = UInt32(bytes.count); ipadResponderCopy(bytes, into: &value.bytes)
}

func ipadResponderWithPeerID(
    _ value: String, _ body: (inout ScAuthPeerIdV1) -> Bool
) -> Bool {
    let bytes = Data(value.utf8); var input = ScAuthPeerIdV1()
    input.struct_size = UInt32(MemoryLayout<ScAuthPeerIdV1>.size)
    input.api_version = UInt32(SC_API_VERSION_V1); input.length = UInt32(bytes.count)
    ipadResponderCopy(bytes, into: &input.bytes); return body(&input)
}
