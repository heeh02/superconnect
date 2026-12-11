import CoreMedia
import Foundation

public enum IPadH264SampleError: Error, Equatable {
    case malformedAnnexB
    case awaitingParameterSets
    case formatDescription(OSStatus)
    case blockBuffer(OSStatus)
    case sampleBuffer(OSStatus)
}

/// Converts one bounded H.264 Annex-B access unit into a compressed CoreMedia sample.
/// VideoToolbox owns hardware decode; AVSampleBufferDisplayLayer owns presentation.
public final class IPadH264SampleBuilder {
    private var sequenceParameterSet: [UInt8]?
    private var pictureParameterSet: [UInt8]?
    private var formatDescription: CMVideoFormatDescription?

    public init() {}

    public func reset() {
        sequenceParameterSet = nil
        pictureParameterSet = nil
        formatDescription = nil
    }

    public func makeSampleBuffer(_ accessUnit: IPadVideoAccessUnit) throws -> CMSampleBuffer {
        guard !accessUnit.payload.isEmpty,
              accessUnit.payload.count <= 16 * 1024 * 1024,
              Self.hasAnnexBPrefix(accessUnit.payload) else {
            throw IPadH264SampleError.malformedAnnexB
        }
        let units = Self.splitAnnexB(accessUnit.payload)
        guard !units.isEmpty else { throw IPadH264SampleError.malformedAnnexB }
        var pictures = [[UInt8]]()
        var nextSequence = sequenceParameterSet
        var nextPicture = pictureParameterSet
        for unit in units where !unit.isEmpty {
            switch unit[0] & 0x1f {
            case 7: nextSequence = unit
            case 8: nextPicture = unit
            default: pictures.append(unit)
            }
        }
        if nextSequence != sequenceParameterSet || nextPicture != pictureParameterSet
            || formatDescription == nil {
            guard let nextSequence, let nextPicture else {
                throw IPadH264SampleError.awaitingParameterSets
            }
            let nextFormat = try makeFormat(sequence: nextSequence, picture: nextPicture)
            sequenceParameterSet = nextSequence
            pictureParameterSet = nextPicture
            formatDescription = nextFormat
        }
        guard let formatDescription else { throw IPadH264SampleError.awaitingParameterSets }
        guard !pictures.isEmpty else { throw IPadH264SampleError.malformedAnnexB }

        var avcc = [UInt8]()
        avcc.reserveCapacity(pictures.reduce(0) { $0 + $1.count + 4 })
        for picture in pictures {
            let length = UInt32(picture.count)
            avcc.append(UInt8((length >> 24) & 0xff))
            avcc.append(UInt8((length >> 16) & 0xff))
            avcc.append(UInt8((length >> 8) & 0xff))
            avcc.append(UInt8(length & 0xff))
            avcc.append(contentsOf: picture)
        }
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: avcc.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: avcc.count,
            flags: 0,
            blockBufferOut: &block
        )
        guard status == kCMBlockBufferNoErr, let block else {
            throw IPadH264SampleError.blockBuffer(status)
        }
        status = avcc.withUnsafeBytes { bytes in
            CMBlockBufferReplaceDataBytes(
                with: bytes.baseAddress!, blockBuffer: block,
                offsetIntoDestination: 0, dataLength: avcc.count)
        }
        guard status == kCMBlockBufferNoErr else { throw IPadH264SampleError.blockBuffer(status) }
        var timing = CMSampleTimingInfo(
            duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid)
        var sampleSize = avcc.count
        var sample: CMSampleBuffer?
        status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sample
        )
        guard status == noErr, let sample else { throw IPadH264SampleError.sampleBuffer(status) }
        return sample
    }

    private func makeFormat(
        sequence: [UInt8], picture: [UInt8]
    ) throws -> CMVideoFormatDescription {
        var created: CMFormatDescription?
        let status: OSStatus = sequence.withUnsafeBufferPointer { sequenceBuffer in
            picture.withUnsafeBufferPointer { pictureBuffer in
                var pointers = [sequenceBuffer.baseAddress!, pictureBuffer.baseAddress!]
                var sizes = [sequenceBuffer.count, pictureBuffer.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: &pointers,
                    parameterSetSizes: &sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &created
                )
            }
        }
        guard status == noErr, let created else {
            throw IPadH264SampleError.formatDescription(status)
        }
        return created
    }

    private static func hasAnnexBPrefix(_ data: Data) -> Bool {
        let prefix = [UInt8](data.prefix(4))
        return prefix.starts(with: [0, 0, 1]) || prefix == [0, 0, 0, 1]
    }

    static func splitAnnexB(_ data: Data) -> [[UInt8]] {
        let bytes = [UInt8](data)
        func prefix(at index: Int) -> Int {
            if index + 3 < bytes.count, bytes[index...index + 3] == [0, 0, 0, 1] { return 4 }
            if index + 2 < bytes.count, bytes[index...index + 2] == [0, 0, 1] { return 3 }
            return 0
        }
        var output = [[UInt8]]()
        var index = 0
        while index < bytes.count, prefix(at: index) == 0 { index += 1 }
        while index < bytes.count {
            let length = prefix(at: index)
            guard length > 0 else { break }
            let start = index + length
            var end = start
            while end < bytes.count, prefix(at: end) == 0 { end += 1 }
            if end > start { output.append(Array(bytes[start..<end])) }
            index = end
        }
        return output
    }
}
