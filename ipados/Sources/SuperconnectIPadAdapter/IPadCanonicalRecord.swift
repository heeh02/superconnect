import Foundation

public enum IPadRecordError: Error, Equatable {
    case invalidConfiguration
    case unsupportedChannel
    case coreFailure(Int32)
}

public struct IPadOpenedRecord: Equatable {
    public let flags: UInt8
    public let payload: Data
}

public enum IPadRecordRole: Sendable { case initiator, responder }

/// One responder session's canonical record handles. Rust owns keys, counters and replay state.
public final class IPadCanonicalRecordRuntime {
    private var sealer: OpaquePointer?
    private var opener: OpaquePointer?

    public init(
        pairSecret: Data, initiatorPeerID: String, responderPeerID: String,
        responderChallenge: Data, initiatorChallenge: Data, role: IPadRecordRole
    ) throws {
        guard pairSecret.count == Int(SC_RECORD_PAIR_SECRET_BYTES),
              responderChallenge.count == Int(SC_RECORD_CHALLENGE_BYTES),
              initiatorChallenge.count == Int(SC_RECORD_CHALLENGE_BYTES) else {
            throw IPadRecordError.invalidConfiguration
        }
        let context = try Self.context(
            initiator: initiatorPeerID, responder: responderPeerID,
            responderChallenge: responderChallenge, initiatorChallenge: initiatorChallenge)
        let sealDirection = role == .initiator
            ? UInt8(SC_RECORD_DIRECTION_INITIATOR_TO_RESPONDER)
            : UInt8(SC_RECORD_DIRECTION_RESPONDER_TO_INITIATOR)
        let openDirection = role == .initiator
            ? UInt8(SC_RECORD_DIRECTION_RESPONDER_TO_INITIATOR)
            : UInt8(SC_RECORD_DIRECTION_INITIATOR_TO_RESPONDER)
        var sealConfig = Self.config(secret: pairSecret, context: context,
                                     direction: sealDirection)
        var openConfig = Self.config(secret: pairSecret, context: context,
                                     direction: openDirection)
        defer { Self.zero(&sealConfig); Self.zero(&openConfig) }
        var madeSealer: OpaquePointer?
        let sealStatus = sc_record_sealer_new_v1(&sealConfig, &madeSealer)
        guard sealStatus == SC_OK, let madeSealer else { throw IPadRecordError.coreFailure(sealStatus) }
        var madeOpener: OpaquePointer?
        let openStatus = sc_record_opener_new_v1(&openConfig, &madeOpener)
        guard openStatus == SC_OK, let madeOpener else {
            precondition(sc_record_sealer_free_v1(madeSealer) == SC_OK)
            throw IPadRecordError.coreFailure(openStatus)
        }
        sealer = madeSealer; opener = madeOpener
    }

    deinit {
        if let sealer { precondition(sc_record_sealer_free_v1(sealer) == SC_OK) }
        if let opener { precondition(sc_record_opener_free_v1(opener) == SC_OK) }
    }

    public func seal(channel: UInt8, flags: UInt8, plaintext: Data) throws -> Data {
        guard let sealer else { throw IPadRecordError.invalidConfiguration }
        let type = try Self.type(channel)
        var needed = 0
        let query = plaintext.withUnsafeBytes {
            sc_record_seal_v1(sealer, type, flags, $0.bindMemory(to: UInt8.self).baseAddress,
                              $0.count, nil, 0, &needed)
        }
        guard query == SC_BUFFER_TOO_SMALL,
              needed == plaintext.count + Int(SC_RECORD_OVERHEAD_BYTES) else {
            throw IPadRecordError.coreFailure(query)
        }
        var output = Data(count: needed), written = needed
        let status = plaintext.withUnsafeBytes { input in
            output.withUnsafeMutableBytes { destination in
                sc_record_seal_v1(sealer, type, flags,
                    input.bindMemory(to: UInt8.self).baseAddress, input.count,
                    destination.bindMemory(to: UInt8.self).baseAddress, destination.count, &written)
            }
        }
        guard status == SC_OK, written == output.count else {
            output.resetBytes(in: output.indices); throw IPadRecordError.coreFailure(status)
        }
        return output
    }

    public func open(channel: UInt8, record: Data) throws -> IPadOpenedRecord {
        guard let opener else { throw IPadRecordError.invalidConfiguration }
        let type = try Self.type(channel)
        var flags = UInt8.max, needed = 0
        let query = record.withUnsafeBytes {
            sc_record_open_v1(opener, type, $0.bindMemory(to: UInt8.self).baseAddress,
                              $0.count, &flags, nil, 0, &needed)
        }
        guard query == SC_BUFFER_TOO_SMALL,
              needed <= Int(SC_RECORD_MAX_PLAINTEXT_BYTES) else {
            throw IPadRecordError.coreFailure(query)
        }
        var bytes = [UInt8](repeating: 0, count: max(needed, 1)), written = needed
        let status = record.withUnsafeBytes { input in
            bytes.withUnsafeMutableBufferPointer { output in
                sc_record_open_v1(opener, type, input.bindMemory(to: UInt8.self).baseAddress,
                                  input.count, &flags, output.baseAddress, needed, &written)
            }
        }
        guard status == SC_OK, written == needed else {
            _ = bytes.withUnsafeMutableBytes {
                $0.initializeMemory(as: UInt8.self, repeating: 0)
            }
            throw IPadRecordError.coreFailure(status)
        }
        return IPadOpenedRecord(flags: flags, payload: Data(bytes.prefix(needed)))
    }

    private struct Context { let bytes: Data; let generation: UInt64 }

    private static func context(
        initiator: String, responder: String, responderChallenge: Data,
        initiatorChallenge: Data
    ) throws -> Context {
        let initiatorBytes = Data(initiator.utf8), responderBytes = Data(responder.utf8)
        guard !initiatorBytes.isEmpty, initiatorBytes.count <= 128,
              !responderBytes.isEmpty, responderBytes.count <= 128 else {
            throw IPadRecordError.invalidConfiguration
        }
        var request = ScRecordContextRequestV1()
        request.struct_size = UInt32(MemoryLayout<ScRecordContextRequestV1>.size)
        request.api_version = UInt32(SC_API_VERSION_V1)
        request.initiator_peer_id_length = UInt32(initiatorBytes.count)
        request.responder_peer_id_length = UInt32(responderBytes.count)
        copy(responderChallenge, into: &request.responder_challenge)
        copy(initiatorChallenge, into: &request.initiator_challenge)
        copy(initiatorBytes, into: &request.initiator_peer_id)
        copy(responderBytes, into: &request.responder_peer_id)
        defer { zero(&request) }
        var output = ScRecordContextV1()
        output.struct_size = UInt32(MemoryLayout<ScRecordContextV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        let status = sc_record_context_derive_v1(&request, &output)
        guard status == SC_OK, output.session_generation != 0 else {
            throw IPadRecordError.coreFailure(status)
        }
        return Context(bytes: withUnsafeBytes(of: output.bytes) { Data($0) },
                       generation: output.session_generation)
    }

    private static func config(secret: Data, context: Context, direction: UInt8) -> ScRecordConfigV1 {
        var output = ScRecordConfigV1()
        output.struct_size = UInt32(MemoryLayout<ScRecordConfigV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        output.session_generation = context.generation
        output.max_plaintext_bytes = UInt64(SC_RECORD_MAX_PLAINTEXT_BYTES)
        output.direction = direction
        copy(secret, into: &output.pair_secret); copy(context.bytes, into: &output.session_context)
        return output
    }

    private static func type(_ channel: UInt8) throws -> UInt8 {
        switch channel {
        case 0: UInt8(SC_RECORD_TYPE_CONTROL)
        case 1: UInt8(SC_RECORD_TYPE_VIDEO)
        case 2: UInt8(SC_RECORD_TYPE_INPUT)
        default: throw IPadRecordError.unsupportedChannel
        }
    }

    private static func copy<T>(_ source: Data, into output: inout T) {
        withUnsafeMutableBytes(of: &output) { $0.copyBytes(from: source) }
    }
    private static func zero<T>(_ value: inout T) {
        _ = withUnsafeMutableBytes(of: &value) {
            $0.initializeMemory(as: UInt8.self, repeating: 0)
        }
    }
}
