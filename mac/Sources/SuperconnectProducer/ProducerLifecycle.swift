import Foundation
import SuperconnectCore

/// Queue-confined lifecycle facts for one Producer instance. The generation is captured by every
/// external driver callback, so a late callback can be classified without retaining platform state.
struct ProducerLifecycle {
    enum State: Equatable {
        case idle
        case running(UInt64)
        case stopping(UInt64)
        case stopped
    }

    enum StartError: Error {
        case alreadyRunning
        case generationExhausted
    }

    private let runtime = PortableSourceLifecycleRuntime()

    var state: State {
        let snapshot = runtime.snapshot()
        switch snapshot.phase {
        case .idle: return .idle
        case .running: return .running(requireGeneration(snapshot.activeGeneration))
        case .stopping: return .stopping(requireGeneration(snapshot.activeGeneration))
        case .stopped: return .stopped
        }
    }

    mutating func beginStart() throws -> UInt64 {
        guard let effect = runtime.apply(.startRequested) else {
            preconditionFailure("source lifecycle omitted start effect")
        }
        switch effect {
        case .startDrivers(let generation):
            return generation
        case .rejected(.alreadyRunning, _):
            throw StartError.alreadyRunning
        case .rejected(.generationExhausted, _):
            throw StartError.generationExhausted
        default:
            preconditionFailure("source lifecycle returned invalid start effect")
        }
    }

    func acceptsCallbacks(for generation: UInt64) -> Bool {
        runtime.acceptsCallback(generation: generation)
    }

    mutating func beginStop() -> UInt64? {
        guard let effect = runtime.apply(.stopRequested) else { return nil }
        switch effect {
        case .stopDrivers(let generation): return generation
        case .stopped(nil): return nil
        default: preconditionFailure("source lifecycle returned invalid stop effect")
        }
    }

    mutating func finishStop(generation: UInt64) {
        let effect = runtime.apply(.stopDrained(generation: generation))
        guard effect == nil || effect == .stopped(generation: generation) else {
            preconditionFailure("source lifecycle returned invalid drain effect")
        }
    }

    private func requireGeneration(_ generation: UInt64?) -> UInt64 {
        guard let generation else { preconditionFailure("source lifecycle omitted generation") }
        return generation
    }
}
