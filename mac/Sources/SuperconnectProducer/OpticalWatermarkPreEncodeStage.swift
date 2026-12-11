import CoreVideo
import Foundation

/// Queue-confined, single-use owner for the pre-encode optical watermark. It never requests a mode
/// from product state: only a non-nil typed evidence configuration enables pixel mutation.
public final class OpticalWatermarkPreEncodeStage {
    private enum State {
        case neverBegun
        case active(ownerGeneration: UInt64)
        case stopped
    }

    private let configuration: OpticalWatermarkSessionConfiguration?
    private var state = State.neverBegun
    private var lastSourceFrameID: UInt32 = 0
    private var lastSenderMonotonicUs: UInt64 = 0

    public init(configuration: OpticalWatermarkSessionConfiguration?) {
        self.configuration = configuration
    }

    public var isEnabled: Bool { configuration != nil }

    public func begin(ownerGeneration: UInt64) throws {
        guard configuration != nil else { return }
        guard ownerGeneration > 0 else { throw OpticalWatermarkError.invalidEvidenceGeneration }
        guard case .neverBegun = state else {
            throw OpticalWatermarkError.configurationAlreadyConsumed
        }
        lastSourceFrameID = 0
        lastSenderMonotonicUs = 0
        state = .active(ownerGeneration: ownerGeneration)
    }

    public func stop(ownerGeneration: UInt64) {
        guard configuration != nil,
              case .active(let expected) = state,
              expected == ownerGeneration else { return }
        lastSourceFrameID = 0
        lastSenderMonotonicUs = 0
        state = .stopped
    }

    public func apply(
        to pixelBuffer: CVPixelBuffer,
        sourceFrameID: UInt64,
        senderMonotonicUs: UInt64,
        isSynthetic: Bool,
        ownerGeneration: UInt64
    ) throws -> OpticalWatermarkApplication {
        guard let configuration else { return .disabled }
        guard case .active(let expectedGeneration) = state else {
            throw OpticalWatermarkError.inactive
        }
        guard expectedGeneration == ownerGeneration else {
            throw OpticalWatermarkError.ownerGenerationMismatch(
                expected: expectedGeneration,
                actual: ownerGeneration
            )
        }
        guard !isSynthetic else { throw OpticalWatermarkError.syntheticFrameUnsupported }
        guard let frameID = UInt32(exactly: sourceFrameID), frameID > 0 else {
            throw OpticalWatermarkError.sourceFrameIDOutOfRange(sourceFrameID)
        }
        guard frameID > lastSourceFrameID else {
            throw OpticalWatermarkError.sourceFrameIDNotIncreasing(
                previous: lastSourceFrameID,
                current: frameID
            )
        }
        guard senderMonotonicUs > 0 else {
            throw OpticalWatermarkError.invalidSenderMonotonicTime(senderMonotonicUs)
        }
        guard senderMonotonicUs > lastSenderMonotonicUs else {
            throw OpticalWatermarkError.senderMonotonicTimeNotIncreasing(
                previous: lastSenderMonotonicUs,
                current: senderMonotonicUs
            )
        }

        let payload = OpticalWatermarkPayload(
            sessionIDHash: configuration.sessionIDHash,
            generation: configuration.generation,
            sourceFrameID: frameID,
            senderMonotonicUs: senderMonotonicUs
        )
        try OpticalWatermarkPixelWriter.burn(payload, into: pixelBuffer)
        // Commit monotonic state only after every validation and the physical pixel write succeeded.
        lastSourceFrameID = frameID
        lastSenderMonotonicUs = senderMonotonicUs
        return .applied(pixelBuffer, payload)
    }
}
