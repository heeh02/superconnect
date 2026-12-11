import Foundation

/// The encoder sample's optional sync metadata, kept separate from NAL inspection. When present it
/// must agree with the encoded NALs; when absent, only an actual IDR/BLA/CRA NAL can establish a
/// decoder reference boundary (absence alone never promotes a frame).
enum VideoSampleSync {
    case missing
    case sync
    case notSync
}

enum VideoAccessUnitValidationError: Error, Equatable {
    case invalidNALLengthFieldWidth
    case emptyAccessUnit
    case truncatedNALLengthField
    case emptyNALUnit
    case nalUnitExceedsAccessUnit
    case keyframeMetadataMismatch
}

struct ValidatedVideoAccessUnit: Equatable {
    let annexB: Data
    let isKeyframe: Bool
}

/// Pure, all-or-nothing conversion of one AVCC/HVCC length-prefixed access unit to Annex-B.
/// A local output buffer is returned only after every input byte has been validated and consumed.
enum VideoAccessUnitConverter {
    private static let startCode: [UInt8] = [0, 0, 0, 1]

    static func convert(
        _ data: Data,
        codec: VideoCodec,
        nalLengthFieldBytes: Int,
        sampleSync: VideoSampleSync
    ) throws -> ValidatedVideoAccessUnit {
        try data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            return try convert(
                bytes,
                codec: codec,
                nalLengthFieldBytes: nalLengthFieldBytes,
                sampleSync: sampleSync
            )
        }
    }

    static func convert(
        _ bytes: UnsafeBufferPointer<UInt8>,
        codec: VideoCodec,
        nalLengthFieldBytes: Int,
        sampleSync: VideoSampleSync
    ) throws -> ValidatedVideoAccessUnit {
        guard (1...4).contains(nalLengthFieldBytes) else {
            throw VideoAccessUnitValidationError.invalidNALLengthFieldWidth
        }
        guard !bytes.isEmpty else { throw VideoAccessUnitValidationError.emptyAccessUnit }

        var offset = 0
        var nalCount = 0
        var containsKeyframeNAL = false
        var annexB = Data()

        while offset < bytes.count {
            guard bytes.count - offset >= nalLengthFieldBytes else {
                throw VideoAccessUnitValidationError.truncatedNALLengthField
            }

            var nalLength = 0
            for index in 0..<nalLengthFieldBytes {
                nalLength = (nalLength << 8) | Int(bytes[offset + index])
            }
            offset += nalLengthFieldBytes
            guard nalLength > 0 else { throw VideoAccessUnitValidationError.emptyNALUnit }
            guard nalLength <= bytes.count - offset else {
                throw VideoAccessUnitValidationError.nalUnitExceedsAccessUnit
            }

            let header = bytes[offset]
            switch codec {
            case .h264:
                containsKeyframeNAL = containsKeyframeNAL || (header & 0x1F) == 5
            case .hevc:
                let nalType = (header >> 1) & 0x3F
                containsKeyframeNAL = containsKeyframeNAL || (16...21).contains(Int(nalType))
            }

            annexB.append(contentsOf: startCode)
            annexB.append(bytes.baseAddress! + offset, count: nalLength)
            offset += nalLength
            nalCount += 1
        }

        guard nalCount > 0, offset == bytes.count else {
            throw VideoAccessUnitValidationError.emptyAccessUnit
        }

        let isKeyframe: Bool
        switch (sampleSync, containsKeyframeNAL) {
        case (.sync, true), (.missing, true):
            isKeyframe = true
        case (.notSync, false), (.missing, false):
            isKeyframe = false
        case (.sync, false), (.notSync, true):
            throw VideoAccessUnitValidationError.keyframeMetadataMismatch
        }

        return ValidatedVideoAccessUnit(annexB: annexB, isKeyframe: isKeyframe)
    }
}
