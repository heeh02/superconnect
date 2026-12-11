import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

public enum IPadH264DecoderError: Error, Equatable {
    case missingFormat
    case session(OSStatus)
    case submit(OSStatus)
    case output(OSStatus)
}

public struct IPadDecodedVideoFrame: @unchecked Sendable {
    public let sampleBuffer: CMSampleBuffer
    public let sourceFrameID: UInt64
    public let decodedAtUS: UInt64
}

/// Explicit real-time H.264 decoder. Its callback proves decoder output, never presentation.
public final class IPadH264Decoder: @unchecked Sendable {
    private var session: VTDecompressionSession?

    public init() {}

    deinit {
        if let session { VTDecompressionSessionInvalidate(session) }
    }

    public func reset() {
        invalidate(wait: true)
    }

    public func decode(
        _ sampleBuffer: CMSampleBuffer,
        sourceFrameID: UInt64,
        completion: @escaping @Sendable (Result<IPadDecodedVideoFrame, IPadH264DecoderError>) -> Void
    ) throws {
        guard let format = sampleBuffer.formatDescription else {
            throw IPadH264DecoderError.missingFormat
        }
        let decoder = try ensureSession(format: format)
        let status = VTDecompressionSessionDecodeFrame(
            decoder,
            sampleBuffer: sampleBuffer,
            flags: [._EnableAsynchronousDecompression],
            infoFlagsOut: nil
        ) { status, _, imageBuffer, _, _ in
            guard status == noErr, let imageBuffer else {
                completion(.failure(.output(status)))
                return
            }
            let result = Self.makeSampleBuffer(imageBuffer, sourceFrameID: sourceFrameID)
            completion(result)
        }
        guard status == noErr else { throw IPadH264DecoderError.submit(status) }
    }

    private func ensureSession(format: CMFormatDescription) throws -> VTDecompressionSession {
        if let session,
           VTDecompressionSessionCanAcceptFormatDescription(session, formatDescription: format) {
            return session
        }
        invalidate(wait: true)
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey:
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var created: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: format,
            decoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &created
        )
        guard status == noErr, let created else { throw IPadH264DecoderError.session(status) }
        VTSessionSetProperty(created, key: kVTDecompressionPropertyKey_RealTime,
                             value: kCFBooleanTrue)
        session = created
        return created
    }

    private func invalidate(wait: Bool) {
        guard let session else { return }
        if wait { VTDecompressionSessionWaitForAsynchronousFrames(session) }
        VTDecompressionSessionInvalidate(session)
        self.session = nil
    }

    nonisolated private static func makeSampleBuffer(
        _ imageBuffer: CVImageBuffer,
        sourceFrameID: UInt64
    ) -> Result<IPadDecodedVideoFrame, IPadH264DecoderError> {
        var format: CMVideoFormatDescription?
        var status = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: imageBuffer,
            formatDescriptionOut: &format)
        guard status == noErr, let format else { return .failure(.output(status)) }
        var timing = CMSampleTimingInfo(
            duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid)
        var output: CMSampleBuffer?
        status = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: imageBuffer,
            formatDescription: format, sampleTiming: &timing, sampleBufferOut: &output)
        guard status == noErr, let output else { return .failure(.output(status)) }
        return .success(IPadDecodedVideoFrame(
            sampleBuffer: output, sourceFrameID: sourceFrameID,
            decodedAtUS: DispatchTime.now().uptimeNanoseconds / 1_000))
    }
}
