import Foundation
import SuperconnectCore
import SuperconnectCoreFFI

enum MacPrivateResponderOwnerTransportInspection: Equatable {
    case available
    case ownerUnavailable
    case staleWireGeneration
    case failedClosed
}

/// Narrow transport surface used by the responder control adapter. It exposes no authentication,
/// admission claim, Session reducer, credential, media, or UI operation.
protocol MacPrivateResponderOwnerTransportSending: AnyObject {
    func inspect(
        owner: MacReceiverTransportOwnerID,
        wireGeneration: MacReceiverWireGeneration,
        completion: @escaping (MacPrivateResponderOwnerTransportInspection) -> Void
    )
    func send(
        _ data: Data,
        to owner: MacReceiverTransportOwnerID,
        completion: @escaping (MacReceiverTransportOwnerID, MacReceiverTransportSendResult) -> Void
    )
    func release(
        owner: MacReceiverTransportOwnerID,
        completion: ((MacReceiverTransportCommandResult) -> Void)?
    )
}

extension MacReceiverTransportRuntime: MacPrivateResponderOwnerTransportSending {
    func inspect(
        owner: MacReceiverTransportOwnerID,
        wireGeneration: MacReceiverWireGeneration,
        completion: @escaping (MacPrivateResponderOwnerTransportInspection) -> Void
    ) {
        let inspectOwned: (MacReceiverTransportRuntime) -> Void = { runtime in
            let result: MacPrivateResponderOwnerTransportInspection
            if runtime.failedClosed {
                result = .failedClosed
            } else if runtime.clients[owner] == nil {
                result = .ownerUnavailable
            } else if runtime.clients[owner]?.wireGeneration != wireGeneration {
                result = .staleWireGeneration
            } else {
                result = .available
            }
            completion(result)
        }
        // pendingClientAccepted is emitted on this executor before socket.start. Synchronous
        // inspection on that path lets Session's open completion finish before the first receive.
        if DispatchQueue.getSpecific(key: ownerQueueKey) != nil {
            inspectOwned(self)
        } else {
            enqueue(inspectOwned)
        }
    }
}

/// Owner-scoped effect adapter from typed responder commands to complete CONTROL records. This
/// validates an existing socket identity but deliberately never authenticates or claims it active.
public final class MacPrivateResponderOwnerTransportAdapter:
    MacPrivateResponderTransportDriving,
    MacPrivateResponderCapabilityOutboundSending {
    private let transport: any MacPrivateResponderOwnerTransportSending
    private let wireDriver: MacPrivateSessionControlWireDriver
    private let context: MacPrivateSessionControlWireContext
    private let stateLock = NSLock()
    private var closed = false
    private var secureFrameSealer: ((
        UInt8,
        UInt8,
        Data
    ) -> Result<Data, MacPrivateResponderPlatformError>)?

    public convenience init(
        runtime: MacReceiverTransportRuntime,
        context: MacPrivateSessionControlWireContext
    ) {
        self.init(transport: runtime, context: context)
    }

    init(
        transport: any MacPrivateResponderOwnerTransportSending,
        context: MacPrivateSessionControlWireContext
    ) {
        self.transport = transport
        self.context = context
        wireDriver = MacPrivateSessionControlWireDriver(context: context)
    }

    public func bindSecureFrameSealer(
        _ sealer: @escaping (
            UInt8,
            UInt8,
            Data
        ) -> Result<Data, MacPrivateResponderPlatformError>
    ) {
        stateLock.lock()
        secureFrameSealer = sealer
        stateLock.unlock()
    }

    public func open(
        context operation: MacPrivateResponderOperationContext,
        completion: @escaping (MacPrivateResponderOperationCompletion<Void>) -> Void
    ) {
        guard operation.generation == context.sessionGeneration else {
            completion(.init(context: operation, result: .failure(.init(
                "stale_session_generation"
            ))))
            return
        }
        guard !isClosed else {
            completion(.init(context: operation, result: .failure(.init("released"))))
            return
        }
        let inspection = MacPrivateResponderCompletionGate()
        transport.inspect(owner: context.owner, wireGeneration: context.wireGeneration) { result in
            guard inspection.take() else { return }
            completion(.init(context: operation, result: Self.inspectionResult(result)))
        }
    }

    public func sendHelloAck(
        _ message: MacPrivateResponderHelloAck,
        completion: @escaping (MacPrivateResponderGenerationCompletion<Void>) -> Void
    ) {
        send(.helloAck(message), generation: message.generation) { result in
            completion(.init(generation: message.generation, result: result))
        }
    }

    public func sendEnrollment(
        envelope: MacPrivateResponderPairSecretEnvelope,
        generation: PortableSessionGeneration,
        completion: @escaping (MacPrivateResponderGenerationCompletion<Void>) -> Void
    ) {
        send(.pairSecret(.init(
            generation: generation,
            encryptedSecret: envelope.encryptedSecret,
            salt: envelope.salt,
            nonce: envelope.nonce
        )), generation: generation) { result in
            completion(.init(generation: generation, result: result))
        }
    }

    public func submitFinalAuthAck(
        _ message: MacPrivateResponderFinalAuthAck,
        completion: @escaping (MacPrivateResponderOperationCompletion<Void>) -> Void
    ) {
        send(.authAck(message), generation: message.context.generation) { result in
            completion(.init(context: message.context, result: result))
        }
    }

    public func submitFinalHelloAck(
        _ message: MacPrivateResponderFinalHelloAck,
        completion: @escaping (MacPrivateResponderOperationCompletion<Void>) -> Void
    ) {
        send(.finalHelloAck(message), generation: message.context.generation) { result in
            completion(.init(context: message.context, result: result))
        }
    }

    public func sendCapability(
        _ message: PortableCapabilityMessage,
        completion: @escaping (MacPrivateResponderGenerationCompletion<Void>) -> Void
    ) {
        let generation = context.sessionGeneration
        send(.capability(message), generation: generation) { result in
            completion(.init(generation: generation, result: result))
        }
    }

    public func sendCapabilityIntent(
        _ message: PortableCapabilityIntentOutbound,
        completion: @escaping (MacPrivateResponderGenerationCompletion<Void>) -> Void
    ) {
        let generation = context.sessionGeneration
        let command: MacPrivateResponderSessionOutboundControl
        switch message {
        case .profile(let profile): command = .capabilityIntentProfile(profile)
        case .transaction(let transaction): command = .capabilityIntent(transaction)
        }
        send(command, generation: generation) { result in
            completion(.init(generation: generation, result: result))
        }
    }

    public func requestKeyframe(
        completion: @escaping (MacPrivateResponderGenerationCompletion<Void>) -> Void
    ) {
        let generation = context.sessionGeneration
        send(.requestKeyframe(.init(generation: generation)), generation: generation) { result in
            completion(.init(generation: generation, result: result))
        }
    }

    /// Replies to the established source heartbeat using the canonical Session CONTROL payload.
    /// The caller supplies the source sequence and timestamp; this adapter adds only the local
    /// monotonic receive timestamp before applying the existing authenticated record sealer.
    func sendPong(
        sequence: UInt64,
        t0: UInt64?,
        completion: @escaping (Result<Void, MacPrivateResponderPlatformError>) -> Void
    ) {
        let t1 = max(1, DispatchTime.now().uptimeNanoseconds / 1_000)
        guard let payload = MacPrivateReceiverHeartbeatControl.pongPayload(
            sequence: sequence,
            t0: t0,
            t1: t1
        ) else {
            completion(.failure(.init("heartbeat_encode_failed")))
            return
        }
        sendPayload(
            payload,
            generation: context.sessionGeneration,
            completion: completion
        )
    }

    /// Sends one owner-scoped INPUT record through the same authenticated Record sealer as
    /// CONTROL. Input policy/consent stays above this transport seam.
    func sendInput(
        _ event: InputEvent,
        completion: @escaping (Result<Void, MacPrivateResponderPlatformError>) -> Void
    ) {
        sendPayload(
            InputCodec.encode(event),
            channel: Channel.input.rawValue,
            generation: context.sessionGeneration,
            completion: completion
        )
    }

    /// Clears peer-side input ownership through the canonical CONTROL reset message before an
    /// owner is released or an interactive mirror loses its lease.
    func sendInputReset(
        reason: String,
        completion: @escaping (Result<Void, MacPrivateResponderPlatformError>) -> Void
    ) {
        guard let payload = InputResetControl(reason: reason)?.wirePayload else {
            completion(.failure(.init("input_reset_encode_failed")))
            return
        }
        sendPayload(
            payload,
            channel: Channel.control.rawValue,
            generation: context.sessionGeneration,
            completion: completion
        )
    }

    /// Sends the existing authenticated Session CONTROL Bye. The caller must wait for this
    /// write receipt before releasing the owner, otherwise the source classifies EOF as a
    /// retryable network loss.
    func sendBye(
        completion: @escaping (Result<Void, MacPrivateResponderPlatformError>) -> Void
    ) {
        guard let payload = Self.canonicalByePayload() else {
            completion(.failure(.init("bye_encode_failed")))
            return
        }
        sendPayload(
            payload,
            channel: Channel.control.rawValue,
            generation: context.sessionGeneration,
            completion: completion
        )
    }

    public func close(generation: PortableSessionGeneration) {
        guard generation == context.sessionGeneration else { return }
        stateLock.lock()
        guard !closed else { stateLock.unlock(); return }
        closed = true
        stateLock.unlock()
        wireDriver.release()
        transport.release(owner: context.owner, completion: nil)
    }

    private func send(
        _ command: MacPrivateResponderSessionOutboundControl,
        generation: PortableSessionGeneration,
        completion: @escaping (Result<Void, MacPrivateResponderPlatformError>) -> Void
    ) {
        guard generation == context.sessionGeneration else {
            completion(.failure(.init("stale_session_generation")))
            return
        }
        guard !isClosed else {
            completion(.failure(.init("released")))
            return
        }
        let encoded: MacPrivateSessionOutboundControl
        switch wireDriver.encode(command) {
        case .success(let value): encoded = value
        case .failure(let failure):
            completion(.failure(.init(Self.wireFailureCode(failure.reason))))
            return
        }
        sendPayload(encoded.payload, generation: generation, completion: completion)
    }

    private func sendPayload(
        _ payload: Data,
        channel: UInt8 = Channel.control.rawValue,
        generation: PortableSessionGeneration,
        completion: @escaping (Result<Void, MacPrivateResponderPlatformError>) -> Void
    ) {
        let finish = MacPrivateResponderValueCompletionGate(completion)
        guard generation == context.sessionGeneration else {
            finish.call(.failure(.init("stale_session_generation")))
            return
        }
        guard !isClosed else { finish.call(.failure(.init("released"))); return }
        stateLock.lock()
        let sealer = secureFrameSealer
        stateLock.unlock()
        guard let sealer else {
            finish.call(.failure(.init("secure_frame_sealer_unbound")))
            return
        }
        let recordResult = sealer(channel, 0, payload)
        let record: Data
        switch recordResult {
        case .success(let value): record = value
        case .failure(let failure): finish.call(.failure(failure)); return
        }
        let inspection = MacPrivateResponderCompletionGate()
        transport.inspect(owner: context.owner, wireGeneration: context.wireGeneration) {
            [weak self] result in
            guard inspection.take() else { return }
            guard case .available = result else {
                finish.call(Self.inspectionResult(result))
                return
            }
            guard let self, !self.isClosed else {
                finish.call(.failure(.init("released")))
                return
            }
            self.transport.send(record, to: self.context.owner) { owner, result in
                guard owner == self.context.owner else {
                    finish.call(.failure(.init("send_owner_mismatch")))
                    return
                }
                switch result {
                case .sent: finish.call(.success(()))
                case .ownerUnavailable: finish.call(.failure(.init("owner_unavailable")))
                case .failed(let message):
                    finish.call(.failure(.init("send_failed:\(message)")))
                }
            }
        }
    }

    private var isClosed: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return closed
    }

    private static func inspectionResult(
        _ result: MacPrivateResponderOwnerTransportInspection
    ) -> Result<Void, MacPrivateResponderPlatformError> {
        switch result {
        case .available: .success(())
        case .ownerUnavailable: .failure(.init("owner_unavailable"))
        case .staleWireGeneration: .failure(.init("stale_wire_generation"))
        case .failedClosed: .failure(.init("transport_failed_closed"))
        }
    }

    private static func wireFailureCode(
        _ reason: MacPrivateSessionControlWireFailureReason
    ) -> String {
        switch reason {
        case .staleSessionGeneration: "stale_session_generation"
        case .released: "released"
        default: "control_encode_failed:\(reason)"
        }
    }

    /// Thin native projection of the existing Core Session CONTROL encoder. This does not add a
    /// wire type or a public Core API; it calls the same v1 ABI used by Session.sendBye().
    private static func canonicalByePayload() -> Data? {
        precondition(
            sc_mac_rust_wire_active_marker() == UInt32(SC_API_VERSION_V1),
            "Rust core ABI version mismatch"
        )
        var value = ScSessionControlWireV1()
        value.struct_size = UInt32(MemoryLayout<ScSessionControlWireV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        value.kind = UInt32(SC_SESSION_CONTROL_KIND_BYE_V1)
        var needed = 0
        guard sc_session_control_wire_encode_v1(&value, nil, 0, &needed) == SC_BUFFER_TOO_SMALL,
              needed > 0 else { return nil }
        var output = Data(count: needed)
        let status = output.withUnsafeMutableBytes { bytes in
            sc_session_control_wire_encode_v1(
                &value,
                bytes.bindMemory(to: UInt8.self).baseAddress,
                bytes.count,
                &needed
            )
        }
        return status == SC_OK && needed == output.count ? output : nil
    }
}

private final class MacPrivateResponderCompletionGate {
    private let lock = NSLock()
    private var consumed = false

    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !consumed else { return false }
        consumed = true
        return true
    }
}

private final class MacPrivateResponderValueCompletionGate<Value> {
    private let gate = MacPrivateResponderCompletionGate()
    private let completion: (Value) -> Void

    init(_ completion: @escaping (Value) -> Void) { self.completion = completion }

    func call(_ value: Value) {
        guard gate.take() else { return }
        completion(value)
    }
}
