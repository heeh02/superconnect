import Foundation

/// Retained release marker for the only supported iPadOS product composition.
@_cdecl("sc_ipados_standard_composition_v1")
@inline(never)
public func ipadosStandardCompositionV1() -> UInt32 {
    guard sc_core_abi_version_v1() == UInt32(SC_API_VERSION_V1) else { return 0 }
    return 1
}

public enum IPadCoreError: Error, Equatable {
    case incompatibleABI
    case coreFailure(Int32)
    case malformedFrame
}

public struct IPadCanonicalFrame: Equatable {
    public let channel: UInt8
    public let flags: UInt8
    public let payload: Data
}

public struct IPadVideoConfig: Equatable, Sendable {
    public let width: UInt32
    public let height: UInt32
    public let refreshRate: UInt32
    public let lowLatency: Bool
}

public struct IPadVideoAccessUnitMetadata: Equatable, Sendable {
    public let isSynthetic: Bool
    public let isKeyframe: Bool
    public let sourceFrameID: UInt32
    public let captureTimeMS: UInt32
    public let accessUnitSeq: UInt32
    public let streamEpoch: UInt64

    public init(
        isSynthetic: Bool = false,
        isKeyframe: Bool,
        sourceFrameID: UInt32,
        captureTimeMS: UInt32,
        accessUnitSeq: UInt32,
        streamEpoch: UInt64
    ) {
        self.isSynthetic = isSynthetic
        self.isKeyframe = isKeyframe
        self.sourceFrameID = sourceFrameID
        self.captureTimeMS = captureTimeMS
        self.accessUnitSeq = accessUnitSeq
        self.streamEpoch = streamEpoch
    }
}

public struct IPadVideoAccessUnit: Equatable, Sendable {
    public let payload: Data
    public let keyframe: Bool
    public let metadataPresent: Bool
    public let sourceFrameID: UInt32
    public let streamEpoch: UInt64
    public let wireVersion: UInt32
    public let captureTimeMS: UInt32
    public let accessUnitSeq: UInt32
    public let receiverCompletedAtUS: UInt64

    public init(
        payload: Data,
        keyframe: Bool,
        metadataPresent: Bool,
        sourceFrameID: UInt32,
        streamEpoch: UInt64,
        receiverCompletedAtUS: UInt64,
        wireVersion: UInt32 = 0,
        captureTimeMS: UInt32 = 0,
        accessUnitSeq: UInt32 = 0
    ) {
        self.payload = payload
        self.keyframe = keyframe
        self.metadataPresent = metadataPresent
        self.sourceFrameID = sourceFrameID
        self.streamEpoch = streamEpoch
        self.wireVersion = wireVersion
        self.captureTimeMS = captureTimeMS
        self.accessUnitSeq = accessUnitSeq
        self.receiverCompletedAtUS = receiverCompletedAtUS
    }
}

/// Thin ownership adapter for the canonical Rust ABI. It contains no wire parser or JSON codec.
public enum IPadCoreABI {
    public static func validate() throws {
        guard sc_core_abi_version_v1() == UInt32(SC_API_VERSION_V1),
              sc_core_abi_identity_v1() == sc_ipados_expected_core_abi_identity_v1(),
              sc_ipados_expected_core_abi_identity_v1() != 0
        else { throw IPadCoreError.incompatibleABI }
    }

    public static func encodeInput(_ event: inout ScInputEventV1) throws -> Data {
        try validate()
        event.struct_size = UInt32(MemoryLayout<ScInputEventV1>.size)
        event.api_version = UInt32(SC_API_VERSION_V1)
        event.reserved = 0
        var output = Data(count: Int(SC_INPUT_RECORD_V1_SIZE))
        var needed = output.count
        let status = output.withUnsafeMutableBytes { bytes in
            sc_input_encode_v1(
                &event,
                bytes.bindMemory(to: UInt8.self).baseAddress,
                bytes.count,
                &needed
            )
        }
        guard status == SC_OK, needed == output.count else {
            throw IPadCoreError.coreFailure(status)
        }
        return output
    }

    public static func encodeFrame(channel: UInt8, flags: UInt8, payload: Data) throws -> Data {
        try validate()
        var frame = ScFrameV1()
        frame.struct_size = UInt32(MemoryLayout<ScFrameV1>.size)
        frame.api_version = UInt32(SC_API_VERSION_V1)
        frame.channel = channel
        frame.flags = flags
        var needed = 0
        let query = payload.withUnsafeBytes { bytes in
            frame.payload = bytes.bindMemory(to: UInt8.self).baseAddress
            frame.payload_length = bytes.count
            return sc_frame_encode_v1(&frame, nil, 0, &needed)
        }
        guard query == SC_BUFFER_TOO_SMALL, needed == payload.count + 6 else {
            throw IPadCoreError.coreFailure(query)
        }
        var output = Data(count: needed)
        let capacity = needed
        let status = payload.withUnsafeBytes { input in
            output.withUnsafeMutableBytes { destination in
                frame.payload = input.bindMemory(to: UInt8.self).baseAddress
                return sc_frame_encode_v1(
                    &frame, destination.bindMemory(to: UInt8.self).baseAddress,
                    destination.count, &needed)
            }
        }
        guard status == SC_OK, needed == capacity else { throw IPadCoreError.coreFailure(status) }
        return output
    }

    public static func encodeVideoConfig(_ config: IPadVideoConfig) throws -> Data {
        try validate()
        var value = ScVideoConfigWireV1()
        value.struct_size = UInt32(MemoryLayout<ScVideoConfigWireV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        value.codec = UInt32(SC_VIDEO_CODEC_H264_V1)
        value.hdr = UInt32(SC_VIDEO_HDR_OFF_V1)
        value.width = config.width
        value.height = config.height
        value.refresh_rate = config.refreshRate
        value.low_latency = config.lowLatency ? 1 : 0
        var needed = 0
        guard sc_video_config_wire_encode_v1(&value, nil, 0, &needed) == SC_BUFFER_TOO_SMALL,
              needed > 0 else { throw IPadCoreError.malformedFrame }
        var output = Data(count: needed)
        let expected = needed
        let status = output.withUnsafeMutableBytes { bytes in
            sc_video_config_wire_encode_v1(
                &value, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &needed)
        }
        guard status == SC_OK, needed == expected else { throw IPadCoreError.coreFailure(status) }
        return output
    }

    public static func decodeVideoConfig(_ payload: Data) throws -> IPadVideoConfig {
        try validate()
        var value = ScVideoConfigWireV1()
        value.struct_size = UInt32(MemoryLayout<ScVideoConfigWireV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        let status = payload.withUnsafeBytes { bytes in
            sc_video_config_wire_decode_v1(
                bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &value)
        }
        guard status == SC_OK, value.codec == UInt32(SC_VIDEO_CODEC_H264_V1),
              value.hdr == UInt32(SC_VIDEO_HDR_OFF_V1), value.low_latency <= 1 else {
            throw IPadCoreError.coreFailure(status)
        }
        return IPadVideoConfig(width: value.width, height: value.height,
                               refreshRate: value.refresh_rate, lowLatency: value.low_latency == 1)
    }

    /// The sole iPadOS video-metadata encoder. Rust owns the v2 prefix layout and validation.
    public static func encodeVideoAccessUnitMetadata(
        _ metadata: IPadVideoAccessUnitMetadata
    ) throws -> Data {
        try validate()
        var value = ScVideoMetaV1()
        value.struct_size = UInt32(MemoryLayout<ScVideoMetaV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        value.wire_version = 2
        value.is_synthetic = metadata.isSynthetic ? 1 : 0
        value.is_keyframe = metadata.isKeyframe ? 1 : 0
        value.source_frame_id = metadata.sourceFrameID
        value.capture_time_ms = metadata.captureTimeMS
        value.access_unit_seq = metadata.accessUnitSeq
        value.stream_epoch = metadata.streamEpoch
        value.reserved = 0
        var needed = 0
        let query = sc_video_meta_encode_v1(&value, nil, 0, &needed)
        guard query == SC_BUFFER_TOO_SMALL, needed == Int(SC_VIDEO_META_V2_SIZE) else {
            throw IPadCoreError.coreFailure(query)
        }
        var output = Data(count: needed)
        let status = output.withUnsafeMutableBytes { bytes in
            sc_video_meta_encode_v1(
                &value,
                bytes.bindMemory(to: UInt8.self).baseAddress,
                bytes.count,
                &needed
            )
        }
        guard status == SC_OK, needed == output.count else {
            throw IPadCoreError.coreFailure(status)
        }
        return output
    }

    public static func decodeVideoAccessUnit(
        _ payload: Data, frameFlags: UInt8
    ) throws -> IPadVideoAccessUnit {
        try validate()
        guard !payload.isEmpty else { throw IPadCoreError.malformedFrame }
        var decoded = ScVideoMetaDecodeV1()
        decoded.struct_size = UInt32(MemoryLayout<ScVideoMetaDecodeV1>.size)
        decoded.api_version = UInt32(SC_API_VERSION_V1)
        let status = payload.withUnsafeBytes { bytes in
            sc_video_meta_decode_v1(
                bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &decoded)
        }
        guard status == SC_OK, decoded.result != UInt32(SC_VIDEO_META_MALFORMED) else {
            throw IPadCoreError.coreFailure(status)
        }
        if decoded.result == UInt32(SC_VIDEO_META_VALID) {
            let offset = Int(decoded.payload_offset)
            guard offset < payload.count else { throw IPadCoreError.malformedFrame }
            return IPadVideoAccessUnit(
                payload: payload.subdata(in: offset..<payload.count),
                keyframe: decoded.is_keyframe != 0,
                metadataPresent: true,
                sourceFrameID: decoded.source_frame_id,
                streamEpoch: decoded.stream_epoch,
                receiverCompletedAtUS: DispatchTime.now().uptimeNanoseconds / 1_000,
                wireVersion: decoded.wire_version,
                captureTimeMS: decoded.capture_time_ms,
                accessUnitSeq: decoded.access_unit_seq
            )
        }
        guard decoded.result == UInt32(SC_VIDEO_META_ABSENT) else {
            throw IPadCoreError.malformedFrame
        }
        return IPadVideoAccessUnit(
            payload: payload,
            keyframe: frameFlags & 0x01 != 0,
            metadataPresent: false,
            sourceFrameID: 0,
            streamEpoch: 0,
            receiverCompletedAtUS: DispatchTime.now().uptimeNanoseconds / 1_000
        )
    }

    public static func encodeReceiverProgress(
        _ snapshot: IPadReceiverProgressSnapshot,
        sessionGeneration: UInt32,
        decoderGeneration: UInt64
    ) throws -> Data {
        try validate()
        guard sessionGeneration != 0, decoderGeneration != 0,
              snapshot.stageCounts.count == Int(SC_RECEIVER_PROGRESS_STAGE_COUNT),
              snapshot.latestSourceFrameIDs.count == Int(SC_RECEIVER_PROGRESS_STAGE_COUNT)
        else { throw IPadCoreError.malformedFrame }
        var value = ScReceiverProgressWireV1()
        value.struct_size = UInt32(MemoryLayout<ScReceiverProgressWireV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        value.session_generation = sessionGeneration
        value.awaiting_keyframe = snapshot.phase == UInt32(
            SC_RECEIVER_PROGRESS_PHASE_AWAITING_ANCHOR) ? 1 : 0
        value.decoder_generation = decoderGeneration
        guard snapshot.latestSourceFrameIDs.prefix(
            Int(SC_RECEIVER_PROGRESS_TRANSITION_COUNT)).allSatisfy({ $0 <= UInt32.max })
        else { throw IPadCoreError.malformedFrame }
        withUnsafeMutableBytes(of: &value.stage_counts) { raw in
            let output = raw.bindMemory(to: UInt64.self)
            for index in 0..<Int(SC_RECEIVER_PROGRESS_TRANSITION_COUNT) {
                output[index] = snapshot.stageCounts[index]
            }
        }
        withUnsafeMutableBytes(of: &value.latest_source_frame_ids) { raw in
            let output = raw.bindMemory(to: UInt32.self)
            for index in 0..<Int(SC_RECEIVER_PROGRESS_TRANSITION_COUNT) {
                output[index] = UInt32(snapshot.latestSourceFrameIDs[index])
            }
        }
        var needed = 0
        guard sc_receiver_progress_wire_encode_v1(&value, nil, 0, &needed)
                == SC_BUFFER_TOO_SMALL, needed > 0 else {
            throw IPadCoreError.malformedFrame
        }
        var output = Data(count: needed)
        let capacity = needed
        let status = output.withUnsafeMutableBytes { bytes in
            sc_receiver_progress_wire_encode_v1(
                &value, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &needed)
        }
        guard status == SC_OK, needed == capacity else { throw IPadCoreError.coreFailure(status) }
        return output
    }

    /// Encodes the fixed-layout handshake record through the canonical Rust JSON authority.
    /// The caller owns only typed platform facts and never constructs protocol JSON.
    public static func encodeSessionHello(_ input: inout ScSessionHelloWireV1) throws -> Data {
        try validate()
        input.struct_size = UInt32(MemoryLayout<ScSessionHelloWireV1>.size)
        input.api_version = UInt32(SC_API_VERSION_V1)
        var needed = 0
        guard sc_session_hello_wire_encode_v1(&input, nil, 0, &needed) == SC_BUFFER_TOO_SMALL,
              needed > 0 else { throw IPadCoreError.malformedFrame }
        var output = Data(count: needed)
        let capacity = needed
        let status = output.withUnsafeMutableBytes { bytes in
            sc_session_hello_wire_encode_v1(
                &input, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &needed)
        }
        guard status == SC_OK, needed == capacity else { throw IPadCoreError.coreFailure(status) }
        return output
    }

    public static func decodeSessionHello(_ payload: Data) throws -> ScSessionHelloWireV1 {
        try validate()
        var output = ScSessionHelloWireV1()
        output.struct_size = UInt32(MemoryLayout<ScSessionHelloWireV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        let status = payload.withUnsafeBytes { bytes in
            sc_session_hello_wire_decode_v1(
                bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &output)
        }
        guard status == SC_OK else { throw IPadCoreError.coreFailure(status) }
        return output
    }

    public static func encodeSessionControl(_ input: inout ScSessionControlWireV1) throws -> Data {
        try validate()
        input.struct_size = UInt32(MemoryLayout<ScSessionControlWireV1>.size)
        input.api_version = UInt32(SC_API_VERSION_V1)
        var needed = 0
        guard sc_session_control_wire_encode_v1(&input, nil, 0, &needed) == SC_BUFFER_TOO_SMALL,
              needed > 0 else { throw IPadCoreError.malformedFrame }
        var output = Data(count: needed), written = needed
        let status = output.withUnsafeMutableBytes {
            sc_session_control_wire_encode_v1(
                &input, $0.bindMemory(to: UInt8.self).baseAddress, $0.count, &written)
        }
        guard status == SC_OK, written == needed else { throw IPadCoreError.coreFailure(status) }
        return output
    }

    public static func decodeSessionControl(_ payload: Data) throws -> ScSessionControlWireV1 {
        try validate()
        var output = ScSessionControlWireV1()
        output.struct_size = UInt32(MemoryLayout<ScSessionControlWireV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        let status = payload.withUnsafeBytes {
            sc_session_control_wire_decode_v1(
                $0.bindMemory(to: UInt8.self).baseAddress, $0.count, &output)
        }
        guard status == SC_OK else { throw IPadCoreError.coreFailure(status) }
        return output
    }
}

/// Serial pull-decoder. Borrowed Rust payload bytes are copied before the view is consumed.
public final class IPadCanonicalFrameDecoder {
    private var handle: OpaquePointer?

    public init(maxBufferedBytes: Int = 0) throws {
        try IPadCoreABI.validate()
        guard maxBufferedBytes >= 0 else { throw IPadCoreError.malformedFrame }
        var config = ScFrameDecoderConfigV1()
        config.struct_size = UInt32(MemoryLayout<ScFrameDecoderConfigV1>.size)
        config.api_version = UInt32(SC_API_VERSION_V1)
        config.max_buffered_bytes = maxBufferedBytes
        var created: OpaquePointer?
        let status = sc_frame_decoder_new_v1(&config, &created)
        guard status == SC_OK, let created else { throw IPadCoreError.coreFailure(status) }
        handle = created
    }

    deinit {
        if let handle { precondition(sc_frame_decoder_free_v1(handle) == SC_OK) }
    }

    public func push(_ bytes: Data) throws -> [IPadCanonicalFrame] {
        guard let handle else { throw IPadCoreError.malformedFrame }
        let pushed = bytes.withUnsafeBytes { raw in
            sc_frame_decoder_push_v1(
                handle,
                raw.bindMemory(to: UInt8.self).baseAddress,
                raw.count
            )
        }
        guard pushed == SC_OK else {
            _ = sc_frame_decoder_reset_v1(handle)
            throw IPadCoreError.coreFailure(pushed)
        }

        var frames = [IPadCanonicalFrame]()
        while true {
            var view = ScFrameViewV1()
            view.struct_size = UInt32(MemoryLayout<ScFrameViewV1>.size)
            view.api_version = UInt32(SC_API_VERSION_V1)
            let status = sc_frame_decoder_next_v1(handle, &view)
            if status == SC_NO_FRAME { return frames }
            guard status == SC_OK else {
                _ = sc_frame_decoder_reset_v1(handle)
                throw IPadCoreError.coreFailure(status)
            }
            guard view.payload_length == 0 || view.payload != nil else {
                _ = sc_frame_decoder_reset_v1(handle)
                throw IPadCoreError.malformedFrame
            }
            let payload = view.payload_length == 0
                ? Data()
                : Data(bytes: view.payload!, count: view.payload_length)
            let consumed = sc_frame_decoder_consume_v1(handle, view.generation)
            guard consumed == SC_OK else {
                _ = sc_frame_decoder_reset_v1(handle)
                throw IPadCoreError.coreFailure(consumed)
            }
            frames.append(IPadCanonicalFrame(
                channel: view.channel,
                flags: view.flags,
                payload: payload
            ))
        }
    }
}
