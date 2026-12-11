import Foundation
import CoreMedia
import CoreVideo

/// Stable identity for one compressed access unit and its decoded image.
///
/// The generation prevents callbacks from a retired VideoToolbox session from contaminating a new
/// receiver session. `sourceFrameID` is the sender's identity, not a local FIFO index, and the exact
/// PTS is retained instead of reconstructed from callback order.
public struct VideoAccessUnitIdentity: Equatable {
    public let generation: UInt64
    public let sourceFrameID: UInt64
    public let presentationTimeStamp: CMTime

    public init(
        generation: UInt64,
        sourceFrameID: UInt64,
        presentationTimeStamp: CMTime
    ) {
        self.generation = generation
        self.sourceFrameID = sourceFrameID
        self.presentationTimeStamp = presentationTimeStamp
    }
}

/// One complete Annex-B access unit accepted at the private Mac receiver boundary.
public struct EncodedVideoAccessUnit {
    public let data: Data
    public let isAnchor: Bool
    public let identity: VideoAccessUnitIdentity

    public init(data: Data, isAnchor: Bool, identity: VideoAccessUnitIdentity) {
        self.data = data
        self.isAnchor = isAnchor
        self.identity = identity
    }
}

/// A decoded image carrying the exact identity captured by its individual VT submission callback.
public struct DecodedVideoFrame {
    public let pixelBuffer: CVPixelBuffer
    public let identity: VideoAccessUnitIdentity

    public init(pixelBuffer: CVPixelBuffer, identity: VideoAccessUnitIdentity) {
        self.pixelBuffer = pixelBuffer
        self.identity = identity
    }
}

public enum VideoDecoderInvalidReason: Equatable {
    case invalidIdentity
    case malformedAnnexB
    case anchorMissingParameterSets
    case missingPicture
    case progressRejected
}

public enum VideoDecoderInputStage: Equatable {
    case formatDescription
    case blockBufferCreate
    case blockBufferFill
    case sampleBufferCreate
    case decompressionSessionCreate
    case decodeSubmit
}

/// Synchronous and exhaustive outcome of attempting to submit one complete AU.
///
/// Only `.accepted` means the AU entered VideoToolbox. Output remains asynchronous and is reported by
/// `VideoDecoder.onDecoded` with the same `VideoAccessUnitIdentity`.
public enum VideoDecoderSubmitResult: Equatable {
    case accepted(VideoAccessUnitIdentity)
    case awaitingAnchor(VideoAccessUnitIdentity)
    case invalid(VideoAccessUnitIdentity, reason: VideoDecoderInvalidReason)
    case inputFailure(VideoAccessUnitIdentity, stage: VideoDecoderInputStage, status: OSStatus)
    case staleGeneration(VideoAccessUnitIdentity, currentGeneration: UInt64)
    case fatal(VideoAccessUnitIdentity)
}

/// Asynchronous decoder failure bound to the exact submitted AU that triggered the callback.
public struct VideoDecoderFatalEvent: Equatable {
    public let identity: VideoAccessUnitIdentity
    public let status: OSStatus

    public init(identity: VideoAccessUnitIdentity, status: OSStatus) {
        self.identity = identity
        self.status = status
    }
}

protocol ReceiverVideoDecoding: AnyObject {
    var onDecoded: ((DecodedVideoFrame) -> Void)? { get set }
    var onFatal: ((VideoDecoderFatalEvent) -> Void)? { get set }
    func submit(_ accessUnit: EncodedVideoAccessUnit) -> VideoDecoderSubmitResult
    func reset(generation: UInt64)
}
