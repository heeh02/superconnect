import Foundation
import VideoToolbox
import CoreMedia
import CoreVideo

/// Negotiated video codec, independent from the producer module.
public enum ConsumerCodec: String {
    case h264
    case hevc

    public static func from(_ value: String) -> ConsumerCodec {
        value.lowercased() == "hevc" ? .hevc : .h264
    }
}

/// Single-owner H.264/HEVC decoder for the private Mac reverse-sink product.
///
/// `submit(_:)` is the primary path. It returns an exhaustive synchronous admission result and emits
/// exactly one decoded-pixel callback per VideoToolbox output. The callback captures identity in the
/// per-frame completion closure; it never guesses identity from FIFO order or callback PTS.
///
/// `decode(_:isKeyframe:pts:)` and `onSampleBuffer` remain as a compatibility surface. The primary
/// path never invokes `onSampleBuffer`, so a `MacReceiverMediaRuntime` cannot accidentally ask both
/// this decoder and `AVSampleBufferDisplayLayer` to decode the same compressed AU.
public final class VideoDecoder: ReceiverVideoDecoding {
    private let codec: ConsumerCodec
    private var currentGeneration: UInt64
    private var formatDescription: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private var lastParameterSets: [[UInt8]] = []
    private var compatibilitySourceFrameID: UInt64 = 0

    public var onDecoded: ((DecodedVideoFrame) -> Void)?
    public var onFatal: ((VideoDecoderFatalEvent) -> Void)?
    /// Compressed compatibility sample. Do not combine this with the primary `submit(_:)` path.
    public var onSampleBuffer: ((CMSampleBuffer) -> Void)?
    public var onError: ((String) -> Void)?

    public init(codec: ConsumerCodec, generation: UInt64 = 1) {
        self.codec = codec
        self.currentGeneration = generation
    }

    deinit { invalidateSession(waitForFrames: false) }

    public func submit(_ accessUnit: EncodedVideoAccessUnit) -> VideoDecoderSubmitResult {
        switch prepare(accessUnit) {
        case .rejected(let result):
            return result
        case .ready(let sampleBuffer):
            return decodeSampleBuffer(sampleBuffer, identity: accessUnit.identity)
        }
    }

    /// Compatibility adapter for the original consumer API. An invalid PTS is normalized to zero and
    /// a local nonzero identity is generated because the old signature carried no remote identity.
    public func decode(_ annexB: Data, isKeyframe: Bool, pts: CMTime = .invalid) {
        compatibilitySourceFrameID &+= 1
        if compatibilitySourceFrameID == 0 { compatibilitySourceFrameID = 1 }
        let identity = VideoAccessUnitIdentity(
            generation: currentGeneration == 0 ? 1 : currentGeneration,
            sourceFrameID: compatibilitySourceFrameID,
            presentationTimeStamp: pts.isNumeric ? pts : .zero
        )
        let accessUnit = EncodedVideoAccessUnit(
            data: annexB,
            isAnchor: isKeyframe,
            identity: identity
        )
        switch prepare(accessUnit) {
        case .rejected:
            return
        case .ready(let sampleBuffer):
            onSampleBuffer?(sampleBuffer)
            // A legacy display-only caller lets AVSampleBufferDisplayLayer own the sole decode. A
            // pixel callback (or no display callback) keeps the historical VT pixel path alive.
            if onDecoded != nil || onSampleBuffer == nil {
                _ = decodeSampleBuffer(sampleBuffer, identity: identity)
            }
        }
    }

    public func reset(generation: UInt64) {
        guard generation != 0 else { return }
        invalidateSession(waitForFrames: true)
        formatDescription = nil
        lastParameterSets.removeAll(keepingCapacity: false)
        compatibilitySourceFrameID = 0
        currentGeneration = generation
    }

    // MARK: - Annex-B parsing

    static func splitAnnexB(_ data: Data) -> [[UInt8]] {
        let bytes = [UInt8](data)
        let count = bytes.count
        var nals: [[UInt8]] = []
        var index = 0

        func startCodeLength(at position: Int) -> Int {
            if position + 3 < count,
               bytes[position] == 0, bytes[position + 1] == 0,
               bytes[position + 2] == 0, bytes[position + 3] == 1 { return 4 }
            if position + 2 < count,
               bytes[position] == 0, bytes[position + 1] == 0,
               bytes[position + 2] == 1 { return 3 }
            return 0
        }

        while index < count, startCodeLength(at: index) == 0 { index += 1 }
        while index < count {
            let prefix = startCodeLength(at: index)
            guard prefix > 0 else { break }
            let nalStart = index + prefix
            var next = nalStart
            while next < count, startCodeLength(at: next) == 0 { next += 1 }
            if next > nalStart { nals.append(Array(bytes[nalStart..<next])) }
            index = next
        }
        return nals
    }

    private func startsWithAnnexBPrefix(_ data: Data) -> Bool {
        let prefix = Array(data.prefix(4))
        return prefix.starts(with: [0, 0, 1]) || prefix == [0, 0, 0, 1]
    }

    private func nalType(_ nal: [UInt8]) -> Int? {
        guard let first = nal.first else { return nil }
        return codec == .hevc ? Int((first >> 1) & 0x3F) : Int(first & 0x1F)
    }

    private func isParameterSet(_ type: Int) -> Bool {
        codec == .hevc ? (type == 32 || type == 33 || type == 34) : (type == 7 || type == 8)
    }

    // MARK: - Preparation

    private enum Preparation {
        case ready(CMSampleBuffer)
        case rejected(VideoDecoderSubmitResult)
    }

    private func prepare(_ accessUnit: EncodedVideoAccessUnit) -> Preparation {
        let identity = accessUnit.identity
        guard identity.generation != 0, identity.sourceFrameID != 0,
              identity.presentationTimeStamp.isNumeric else {
            return .rejected(.invalid(identity, reason: .invalidIdentity))
        }
        guard identity.generation == currentGeneration else {
            return .rejected(.staleGeneration(identity, currentGeneration: currentGeneration))
        }
        guard startsWithAnnexBPrefix(accessUnit.data) else {
            return .rejected(.invalid(identity, reason: .malformedAnnexB))
        }
        let nals = Self.splitAnnexB(accessUnit.data)
        guard !nals.isEmpty else {
            return .rejected(.invalid(identity, reason: .malformedAnnexB))
        }

        var parameterSets: [[UInt8]] = []
        var pictureNals: [[UInt8]] = []
        for nal in nals {
            guard let type = nalType(nal) else { continue }
            if isParameterSet(type) { parameterSets.append(nal) }
            else { pictureNals.append(nal) }
        }

        if !parameterSets.isEmpty, parameterSets != lastParameterSets {
            if let failure = rebuild(with: parameterSets, identity: identity) {
                return .rejected(failure)
            }
            lastParameterSets = parameterSets
        }

        guard formatDescription != nil else {
            return .rejected(accessUnit.isAnchor
                ? .invalid(identity, reason: .anchorMissingParameterSets)
                : .awaitingAnchor(identity))
        }
        guard !pictureNals.isEmpty else {
            return .rejected(.invalid(identity, reason: .missingPicture))
        }
        switch makeSampleBuffer(pictureNals: pictureNals, identity: identity) {
        case .success(let sampleBuffer): return .ready(sampleBuffer)
        case .failure(let failure): return .rejected(failure)
        }
    }

    private func rebuild(
        with parameterSets: [[UInt8]],
        identity: VideoAccessUnitIdentity
    ) -> VideoDecoderSubmitResult? {
        var format: CMFormatDescription?
        let status: OSStatus = parameterSets.withUnsafeParameterSetPointers { pointers, sizes in
            if codec == .hevc {
                return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: pointers.count,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    extensions: nil,
                    formatDescriptionOut: &format
                )
            }
            return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: kCFAllocatorDefault,
                parameterSetCount: pointers.count,
                parameterSetPointers: pointers,
                parameterSetSizes: sizes,
                nalUnitHeaderLength: 4,
                formatDescriptionOut: &format
            )
        }
        guard status == noErr, let format else {
            return failure(identity, .formatDescription, status)
        }
        invalidateSession(waitForFrames: true)
        formatDescription = format
        return nil
    }

    private func ensureSession(
        identity: VideoAccessUnitIdentity
    ) -> Result<VTDecompressionSession, VideoDecoderPreparationError> {
        if let session { return .success(session) }
        guard let formatDescription else {
            return .failure(.init(stage: .formatDescription, status: OSStatus(paramErr)))
        }
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey:
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ]
        var created: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDescription,
            decoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &created
        )
        guard status == noErr, let created else {
            return .failure(.init(stage: .decompressionSessionCreate, status: status))
        }
        session = created
        return .success(created)
    }

    // MARK: - Sample and decode

    private struct VideoDecoderPreparationError: Error {
        let stage: VideoDecoderInputStage
        let status: OSStatus
    }

    private enum SamplePreparation {
        case success(CMSampleBuffer)
        case failure(VideoDecoderSubmitResult)
    }

    private func makeSampleBuffer(
        pictureNals: [[UInt8]],
        identity: VideoAccessUnitIdentity
    ) -> SamplePreparation {
        guard let formatDescription else {
            return .failure(failure(identity, .formatDescription, OSStatus(paramErr)))
        }
        var avcc: [UInt8] = []
        avcc.reserveCapacity(pictureNals.reduce(0) { $0 + $1.count + 4 })
        for nal in pictureNals {
            let length = UInt32(nal.count)
            avcc.append(UInt8((length >> 24) & 0xFF))
            avcc.append(UInt8((length >> 16) & 0xFF))
            avcc.append(UInt8((length >> 8) & 0xFF))
            avcc.append(UInt8(length & 0xFF))
            avcc.append(contentsOf: nal)
        }

        var blockBuffer: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: avcc.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: avcc.count,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == kCMBlockBufferNoErr, let blockBuffer else {
            return .failure(failure(identity, .blockBufferCreate, status))
        }
        status = avcc.withUnsafeBytes { bytes in
            CMBlockBufferReplaceDataBytes(
                with: bytes.baseAddress!,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: avcc.count
            )
        }
        guard status == kCMBlockBufferNoErr else {
            return .failure(failure(identity, .blockBufferFill, status))
        }

        var sampleBuffer: CMSampleBuffer?
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: identity.presentationTimeStamp,
            decodeTimeStamp: .invalid
        )
        var sampleSize = avcc.count
        status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard status == noErr, let sampleBuffer else {
            return .failure(failure(identity, .sampleBufferCreate, status))
        }
        return .success(sampleBuffer)
    }

    private func decodeSampleBuffer(
        _ sampleBuffer: CMSampleBuffer,
        identity: VideoAccessUnitIdentity
    ) -> VideoDecoderSubmitResult {
        let decoderSession: VTDecompressionSession
        switch ensureSession(identity: identity) {
        case .success(let value): decoderSession = value
        case .failure(let error): return failure(identity, error.stage, error.status)
        }
        let status = VTDecompressionSessionDecodeFrame(
            decoderSession,
            sampleBuffer: sampleBuffer,
            flags: [._EnableAsynchronousDecompression],
            infoFlagsOut: nil
        ) { [weak self] status, _, imageBuffer, _, _ in
            guard let self else { return }
            guard status == noErr else {
                self.onError?("decode failed (\(status))")
                self.onFatal?(VideoDecoderFatalEvent(identity: identity, status: status))
                return
            }
            guard let imageBuffer else { return }
            self.onDecoded?(DecodedVideoFrame(pixelBuffer: imageBuffer, identity: identity))
        }
        guard status == noErr else { return failure(identity, .decodeSubmit, status) }
        return .accepted(identity)
    }

    private func failure(
        _ identity: VideoAccessUnitIdentity,
        _ stage: VideoDecoderInputStage,
        _ status: OSStatus
    ) -> VideoDecoderSubmitResult {
        onError?("\(stage) failed (\(status))")
        return .inputFailure(identity, stage: stage, status: status)
    }

    private func invalidateSession(waitForFrames: Bool) {
        guard let session else { return }
        if waitForFrames { VTDecompressionSessionWaitForAsynchronousFrames(session) }
        VTDecompressionSessionInvalidate(session)
        self.session = nil
    }
}

private extension Array where Element == [UInt8] {
    func withUnsafeParameterSetPointers<R>(
        _ body: (_ pointers: [UnsafePointer<UInt8>], _ sizes: [Int]) -> R
    ) -> R {
        func recurse(
            _ index: Int,
            _ pointers: [UnsafePointer<UInt8>],
            _ sizes: [Int]
        ) -> R {
            if index == count { return body(pointers, sizes) }
            return self[index].withUnsafeBufferPointer { buffer in
                recurse(
                    index + 1,
                    pointers + [buffer.baseAddress!],
                    sizes + [buffer.count]
                )
            }
        }
        return recurse(0, [], [])
    }
}
