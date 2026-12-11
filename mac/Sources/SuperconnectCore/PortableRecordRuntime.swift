import Foundation
import SuperconnectCoreFFI

enum PortableRecordError: Error, Equatable {
    case invalidConfiguration
    case unsupportedChannel
    case coreFailure(Int32)
    case malformedOutput
}

struct PortableOpenedRecord: Equatable {
    let flags: UInt8
    let payload: Data
}

/// Single-session SC-RECORD-v1 adapter. Rust exclusively owns keys, counters, and replay state.
final class PortableRecordRuntime {
    static let maxPlaintext = 16 * 1024 * 1024

    private var sealer: OpaquePointer?
    private var opener: OpaquePointer?

    init(
        pairSecret: Data,
        initiatorPeerID: String,
        responderPeerID: String,
        responderChallenge: Data,
        initiatorChallenge: Data,
        sealDirection: UInt8,
        openDirection: UInt8
    ) throws {
        guard pairSecret.count == Int(SC_RECORD_PAIR_SECRET_BYTES),
              responderChallenge.count == Int(SC_RECORD_CHALLENGE_BYTES),
              initiatorChallenge.count == Int(SC_RECORD_CHALLENGE_BYTES)
        else { throw PortableRecordError.invalidConfiguration }
        let context = try Self.deriveContext(
            initiatorPeerID: initiatorPeerID,
            responderPeerID: responderPeerID,
            responderChallenge: responderChallenge,
            initiatorChallenge: initiatorChallenge
        )
        var sealConfig = Self.configuration(
            secret: pairSecret, context: context, direction: sealDirection)
        var openConfig = Self.configuration(
            secret: pairSecret, context: context, direction: openDirection)
        defer {
            _ = withUnsafeMutableBytes(of: &sealConfig) {
                $0.initializeMemory(as: UInt8.self, repeating: 0)
            }
            _ = withUnsafeMutableBytes(of: &openConfig) {
                $0.initializeMemory(as: UInt8.self, repeating: 0)
            }
        }
        var createdSealer: OpaquePointer?
        let sealStatus = sc_record_sealer_new_v1(&sealConfig, &createdSealer)
        guard sealStatus == SC_OK, let createdSealer else {
            throw PortableRecordError.coreFailure(Int32(sealStatus))
        }
        var createdOpener: OpaquePointer?
        let openStatus = sc_record_opener_new_v1(&openConfig, &createdOpener)
        guard openStatus == SC_OK, let createdOpener else {
            precondition(sc_record_sealer_free_v1(createdSealer) == SC_OK)
            throw PortableRecordError.coreFailure(Int32(openStatus))
        }
        sealer = createdSealer
        opener = createdOpener
    }

    deinit {
        if let sealer { precondition(sc_record_sealer_free_v1(sealer) == SC_OK) }
        if let opener { precondition(sc_record_opener_free_v1(opener) == SC_OK) }
    }

    static func initiator(
        pairSecret: Data,
        initiatorPeerID: String,
        responderPeerID: String,
        responderChallenge: Data,
        initiatorChallenge: Data
    ) throws -> PortableRecordRuntime {
        try PortableRecordRuntime(
            pairSecret: pairSecret,
            initiatorPeerID: initiatorPeerID,
            responderPeerID: responderPeerID,
            responderChallenge: responderChallenge,
            initiatorChallenge: initiatorChallenge,
            sealDirection: UInt8(SC_RECORD_DIRECTION_INITIATOR_TO_RESPONDER),
            openDirection: UInt8(SC_RECORD_DIRECTION_RESPONDER_TO_INITIATOR)
        )
    }

    func seal(channel: UInt8, flags: UInt8, plaintext: Data) throws -> Data {
        guard let sealer else { throw PortableRecordError.invalidConfiguration }
        let type = try Self.recordType(channel)
        var needed = 0
        let query = plaintext.withUnsafeBytes { bytes in
            sc_record_seal_v1(
                sealer, type, flags, bytes.bindMemory(to: UInt8.self).baseAddress,
                bytes.count, nil, 0, &needed
            )
        }
        guard query == SC_BUFFER_TOO_SMALL, needed == plaintext.count + Int(SC_RECORD_OVERHEAD_BYTES)
        else { throw PortableRecordError.coreFailure(Int32(query)) }
        var output = Data(count: needed)
        var written = needed
        let status = plaintext.withUnsafeBytes { input in
            output.withUnsafeMutableBytes { destination in
                sc_record_seal_v1(
                    sealer, type, flags, input.bindMemory(to: UInt8.self).baseAddress,
                    input.count, destination.bindMemory(to: UInt8.self).baseAddress,
                    destination.count, &written
                )
            }
        }
        guard status == SC_OK, written == output.count else {
            output.resetBytes(in: output.startIndex..<output.endIndex)
            throw PortableRecordError.coreFailure(Int32(status))
        }
        return output
    }

    func open(channel: UInt8, record: Data) throws -> PortableOpenedRecord {
        guard let opener else { throw PortableRecordError.invalidConfiguration }
        let type = try Self.recordType(channel)
        var flags = UInt8.max
        var needed = 0
        let query = record.withUnsafeBytes { bytes in
            sc_record_open_v1(
                opener, type, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count,
                &flags, nil, 0, &needed
            )
        }
        guard query == SC_BUFFER_TOO_SMALL, needed <= Self.maxPlaintext else {
            throw PortableRecordError.coreFailure(Int32(query))
        }
        var storage = [UInt8](repeating: 0, count: max(1, needed))
        var written = needed
        let status = record.withUnsafeBytes { bytes in
            storage.withUnsafeMutableBufferPointer { destination in
                sc_record_open_v1(
                    opener, type, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count,
                    &flags, destination.baseAddress, needed, &written
                )
            }
        }
        guard status == SC_OK, written == needed else {
            _ = storage.withUnsafeMutableBytes {
                $0.initializeMemory(as: UInt8.self, repeating: 0)
            }
            throw PortableRecordError.coreFailure(Int32(status))
        }
        return PortableOpenedRecord(flags: flags, payload: Data(storage.prefix(needed)))
    }
}

private extension PortableRecordRuntime {
    struct Context {
        let bytes: Data
        let generation: UInt64
    }

    static func recordType(_ channel: UInt8) throws -> UInt8 {
        switch channel {
        case Channel.control.rawValue: return UInt8(SC_RECORD_TYPE_CONTROL)
        case Channel.video.rawValue: return UInt8(SC_RECORD_TYPE_VIDEO)
        case Channel.input.rawValue: return UInt8(SC_RECORD_TYPE_INPUT)
        default: throw PortableRecordError.unsupportedChannel
        }
    }

    static func deriveContext(
        initiatorPeerID: String,
        responderPeerID: String,
        responderChallenge: Data,
        initiatorChallenge: Data
    ) throws -> Context {
        let initiator = Data(initiatorPeerID.utf8)
        let responder = Data(responderPeerID.utf8)
        guard !initiator.isEmpty, initiator.count <= Int(SC_RECORD_MAX_PEER_ID_BYTES),
              !responder.isEmpty, responder.count <= Int(SC_RECORD_MAX_PEER_ID_BYTES)
        else { throw PortableRecordError.invalidConfiguration }
        var request = ScRecordContextRequestV1()
        request.struct_size = UInt32(MemoryLayout<ScRecordContextRequestV1>.size)
        request.api_version = UInt32(SC_API_VERSION_V1)
        request.initiator_peer_id_length = UInt32(initiator.count)
        request.responder_peer_id_length = UInt32(responder.count)
        withUnsafeMutableBytes(of: &request) { raw in
            copy(responderChallenge, to: raw, offset: 24)
            copy(initiatorChallenge, to: raw, offset: 56)
            copy(initiator, to: raw, offset: 88)
            copy(responder, to: raw, offset: 216)
        }
        var output = ScRecordContextV1()
        output.struct_size = UInt32(MemoryLayout<ScRecordContextV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        let status = sc_record_context_derive_v1(&request, &output)
        _ = withUnsafeMutableBytes(of: &request) {
            $0.initializeMemory(as: UInt8.self, repeating: 0)
        }
        guard status == SC_OK, output.session_generation != 0 else {
            throw PortableRecordError.coreFailure(Int32(status))
        }
        let bytes = withUnsafeBytes(of: &output) { Data($0[8..<40]) }
        return Context(bytes: bytes, generation: output.session_generation)
    }

    static func configuration(secret: Data, context: Context, direction: UInt8) -> ScRecordConfigV1 {
        var output = ScRecordConfigV1()
        output.struct_size = UInt32(MemoryLayout<ScRecordConfigV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        output.session_generation = context.generation
        output.max_plaintext_bytes = UInt64(maxPlaintext)
        output.direction = direction
        withUnsafeMutableBytes(of: &output) { raw in
            copy(secret, to: raw, offset: 8)
            copy(context.bytes, to: raw, offset: 40)
        }
        return output
    }

    static func copy(_ data: Data, to destination: UnsafeMutableRawBufferPointer, offset: Int) {
        precondition(offset >= 0 && offset + data.count <= destination.count)
        data.withUnsafeBytes { source in
            guard data.count != 0 else { return }
            destination.baseAddress!.advanced(by: offset)
                .copyMemory(from: source.baseAddress!, byteCount: data.count)
        }
    }
}
