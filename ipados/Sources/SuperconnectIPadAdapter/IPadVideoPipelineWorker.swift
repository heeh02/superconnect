import CoreMedia
import Foundation

public struct IPadVideoPipelineInput: @unchecked Sendable {
    public let payload: Data
    public let keyframe: Bool
    public let metadataPresent: Bool
    public let sourceFrameID: UInt64
    public let streamEpoch: UInt64
    public let receiverCompletedAtUS: UInt64

    public init(
        payload: Data,
        sourceFrameID: UInt64,
        keyframe: Bool = false,
        metadataPresent: Bool = false,
        streamEpoch: UInt64 = 0,
        receiverCompletedAtUS: UInt64 = 0
    ) {
        self.payload = payload
        self.keyframe = keyframe
        self.metadataPresent = metadataPresent
        self.sourceFrameID = sourceFrameID
        self.streamEpoch = streamEpoch
        self.receiverCompletedAtUS = receiverCompletedAtUS
    }
}

/// A prepared sample is never exposed to MainActor; production creates it after `prepare`.
public final class IPadVideoPipelinePrepared: @unchecked Sendable {
    let sampleBuffer: CMSampleBuffer?

    /// Fixture-only preparation token for host tests. Production uses the sample-backed init.
    public init() { sampleBuffer = nil }

    init(sampleBuffer: CMSampleBuffer) { self.sampleBuffer = sampleBuffer }
}

public struct IPadVideoPipelineFrame: @unchecked Sendable {
    public let sampleBuffer: CMSampleBuffer
    public let sourceFrameID: UInt64
    public let decodedAtUS: UInt64

    public init(sampleBuffer: CMSampleBuffer, sourceFrameID: UInt64, decodedAtUS: UInt64) {
        self.sampleBuffer = sampleBuffer
        self.sourceFrameID = sourceFrameID
        self.decodedAtUS = decodedAtUS
    }
}

public enum IPadVideoPipelineProcessingError: Error, Equatable, Sendable {
    case malformedInput
    case awaitingParameterSets
    case processor(String)
    case fixture
}

public protocol IPadVideoPipelineProcessing: AnyObject, Sendable {
    func prepare(_ input: IPadVideoPipelineInput) throws -> IPadVideoPipelinePrepared
    func submit(
        _ prepared: IPadVideoPipelinePrepared,
        sourceFrameID: UInt64,
        completion: @escaping @Sendable (
            Result<IPadVideoPipelineFrame, IPadVideoPipelineProcessingError>
        ) -> Void
    ) throws
    func reset()
}

public enum IPadVideoPipelineRejection: Error, Equatable, Sendable {
    case inactive
    case invalidGeneration
    case staleGeneration
    case maximumInFlight
    case awaitingParameterSets
    case processor
}

public enum IPadVideoPipelineAdmission: Equatable, Sendable {
    case accepted
    case rejected(IPadVideoPipelineRejection)
}

public enum IPadGenerationFence {
    public static func accepts(current: UInt64, incoming: UInt64) -> Bool {
        current != 0 && incoming != 0 && current == incoming
    }
}

public struct IPadVideoPipelineReservation: Hashable, Sendable {
    fileprivate let id: UInt64
    fileprivate let generation: UInt64
}

public enum IPadVideoPipelineReservationResult: Equatable, Sendable {
    case reserved(IPadVideoPipelineReservation)
    case rejected(IPadVideoPipelineRejection)
}

public struct IPadVideoPipelineCompletion: @unchecked Sendable {
    public let generation: UInt64
    public let input: IPadVideoPipelineInput
    public let tracked: Bool
    public let result: Result<IPadVideoPipelineFrame, IPadVideoPipelineProcessingError>
}

/// Serializes sample construction and VideoToolbox work away from MainActor.
/// Reservations are bounded and stale callbacks are dropped without retaining their payload.
public actor IPadVideoPipelineWorker {
    public let maximumInFlight: Int
    private let processor: any IPadVideoPipelineProcessing
    private var currentGeneration: UInt64 = 0
    private var nextReservationID: UInt64 = 0
    private var inFlight = 0
    private var reservations: [UInt64: Reservation] = [:]

    private struct Reservation {
        let generation: UInt64
        let input: IPadVideoPipelineInput
        var prepared: IPadVideoPipelinePrepared?
    }

    public init(processor: any IPadVideoPipelineProcessing, maximumInFlight: Int = 3) {
        precondition(maximumInFlight > 0 && maximumInFlight <= 8)
        self.processor = processor
        self.maximumInFlight = maximumInFlight
    }

    @discardableResult
    public func start(generation: UInt64) -> Bool {
        guard generation != 0 else { return false }
        currentGeneration = generation
        reservations.removeAll(keepingCapacity: true)
        inFlight = 0
        processor.reset()
        return true
    }

    public func reserve(
        _ input: IPadVideoPipelineInput,
        generation: UInt64
    ) -> IPadVideoPipelineReservationResult {
        guard generation != 0 else { return .rejected(.invalidGeneration) }
        guard currentGeneration != 0 else { return .rejected(.inactive) }
        guard IPadGenerationFence.accepts(current: currentGeneration, incoming: generation) else {
            return .rejected(.staleGeneration)
        }
        guard inFlight < maximumInFlight else { return .rejected(.maximumInFlight) }
        nextReservationID = next(nextReservationID)
        let reservation = IPadVideoPipelineReservation(
            id: nextReservationID, generation: generation
        )
        reservations[reservation.id] = Reservation(
            generation: generation, input: input, prepared: nil
        )
        inFlight += 1
        return .reserved(reservation)
    }

    /// Builds CoreMedia samples on this actor before any progress fact is committed.
    public func prepare(_ reservation: IPadVideoPipelineReservation) -> IPadVideoPipelineAdmission {
        guard let value = reservations[reservation.id] else {
            return .rejected(.staleGeneration)
        }
        guard IPadGenerationFence.accepts(
            current: currentGeneration, incoming: value.generation
        ), IPadGenerationFence.accepts(
            current: currentGeneration, incoming: reservation.generation
        ) else {
            drop(reservation)
            return .rejected(.staleGeneration)
        }
        do {
            reservations[reservation.id]?.prepared = try processor.prepare(value.input)
            return .accepted
        } catch IPadVideoPipelineProcessingError.awaitingParameterSets {
            drop(reservation)
            return .rejected(.awaitingParameterSets)
        } catch {
            drop(reservation)
            return .rejected(.processor)
        }
    }

    /// Starts asynchronous decode only after the caller has recorded ordered progress facts.
    public func commit(
        _ reservation: IPadVideoPipelineReservation,
        tracked: Bool,
        completion: @escaping @Sendable (IPadVideoPipelineCompletion) -> Void
    ) -> IPadVideoPipelineAdmission {
        guard let value = reservations[reservation.id],
              value.generation == reservation.generation else {
            return .rejected(.staleGeneration)
        }
        reservations.removeValue(forKey: reservation.id)
        guard IPadGenerationFence.accepts(
                  current: currentGeneration, incoming: value.generation
              ), IPadGenerationFence.accepts(
                  current: currentGeneration, incoming: reservation.generation
              ),
              let prepared = value.prepared else {
            inFlight = max(0, inFlight - 1)
            return .rejected(.staleGeneration)
        }
        do {
            try processor.submit(prepared, sourceFrameID: value.input.sourceFrameID) {
                [weak self] result in
                Task {
                    await self?.complete(
                        input: value.input,
                        generation: reservation.generation,
                        tracked: tracked,
                        result: result,
                        completion: completion
                    )
                }
            }
            return .accepted
        } catch {
            inFlight = max(0, inFlight - 1)
            return .rejected(.processor)
        }
    }

    /// Convenience path retained for host tests and simple non-progress callers.
    @discardableResult
    public func submit(
        _ input: IPadVideoPipelineInput,
        generation: UInt64,
        tracked: Bool = false,
        completion: @escaping @Sendable (IPadVideoPipelineCompletion) -> Void
    ) -> IPadVideoPipelineAdmission {
        switch reserve(input, generation: generation) {
        case .rejected(let reason): return .rejected(reason)
        case .reserved(let reservation):
            switch prepare(reservation) {
            case .rejected(let reason): return .rejected(reason)
            case .accepted:
                return commit(reservation, tracked: tracked, completion: completion)
            }
        }
    }

    public func cancel(_ reservation: IPadVideoPipelineReservation) {
        drop(reservation)
    }

    /// A reset for an old owner is ignored after a new owner has started.
    public func reset(generation: UInt64) {
        guard generation != 0, currentGeneration == generation else { return }
        currentGeneration = 0
        reservations.removeAll(keepingCapacity: true)
        inFlight = 0
        processor.reset()
    }

    public func activeGeneration() -> UInt64 { currentGeneration }
    public func inFlightCount() -> Int { inFlight }

    private func complete(
        input: IPadVideoPipelineInput,
        generation: UInt64,
        tracked: Bool,
        result: Result<IPadVideoPipelineFrame, IPadVideoPipelineProcessingError>,
        completion: @escaping @Sendable (IPadVideoPipelineCompletion) -> Void
    ) {
        guard IPadGenerationFence.accepts(current: currentGeneration, incoming: generation) else {
            return
        }
        guard inFlight > 0 else { return }
        inFlight -= 1
        completion(IPadVideoPipelineCompletion(
            generation: generation, input: input, tracked: tracked, result: result
        ))
    }

    private func drop(_ reservation: IPadVideoPipelineReservation) {
        guard let value = reservations[reservation.id],
              value.generation == reservation.generation else { return }
        reservations.removeValue(forKey: reservation.id)
        inFlight = max(0, inFlight - 1)
    }

    private func next(_ value: UInt64) -> UInt64 { value == UInt64.max ? 1 : value + 1 }
}
