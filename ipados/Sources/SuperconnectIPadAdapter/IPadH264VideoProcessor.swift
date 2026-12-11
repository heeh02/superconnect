import CoreMedia
import Foundation

/// Platform codec adapter owned by IPadVideoPipelineWorker; it has no MainActor entry point.
final class IPadH264VideoProcessor: IPadVideoPipelineProcessing, @unchecked Sendable {
    private let sampleBuilder = IPadH264SampleBuilder()
    private let decoder = IPadH264Decoder()

    func prepare(_ input: IPadVideoPipelineInput) throws -> IPadVideoPipelinePrepared {
        guard input.sourceFrameID <= UInt64(UInt32.max), !input.payload.isEmpty else {
            throw IPadVideoPipelineProcessingError.malformedInput
        }
        let accessUnit = IPadVideoAccessUnit(
            payload: input.payload,
            keyframe: input.keyframe,
            metadataPresent: input.metadataPresent,
            sourceFrameID: UInt32(input.sourceFrameID),
            streamEpoch: input.streamEpoch,
            receiverCompletedAtUS: input.receiverCompletedAtUS
        )
        let sample: CMSampleBuffer
        do {
            sample = try sampleBuilder.makeSampleBuffer(accessUnit)
        } catch IPadH264SampleError.awaitingParameterSets {
            throw IPadVideoPipelineProcessingError.awaitingParameterSets
        } catch {
            throw IPadVideoPipelineProcessingError.processor(String(describing: error))
        }
        return IPadVideoPipelinePrepared(sampleBuffer: sample)
    }

    func submit(
        _ prepared: IPadVideoPipelinePrepared,
        sourceFrameID: UInt64,
        completion: @escaping @Sendable (
            Result<IPadVideoPipelineFrame, IPadVideoPipelineProcessingError>
        ) -> Void
    ) throws {
        guard let sample = prepared.sampleBuffer else {
            throw IPadVideoPipelineProcessingError.processor("missing prepared sample")
        }
        do {
            try decoder.decode(sample, sourceFrameID: sourceFrameID) { result in
                switch result {
                case .success(let frame):
                    completion(.success(IPadVideoPipelineFrame(
                        sampleBuffer: frame.sampleBuffer,
                        sourceFrameID: frame.sourceFrameID,
                        decodedAtUS: frame.decodedAtUS
                    )))
                case .failure(let error):
                    completion(.failure(.processor(String(describing: error))))
                }
            }
        } catch {
            throw IPadVideoPipelineProcessingError.processor(String(describing: error))
        }
    }

    func reset() {
        decoder.reset()
        sampleBuilder.reset()
    }
}
