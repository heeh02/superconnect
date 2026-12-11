import Foundation
import SuperconnectCoreFFI

public enum PortableSourceLifecyclePhase: UInt32, Equatable, Sendable {
    case idle = 1
    case running = 2
    case stopping = 3
    case stopped = 4
}

public enum PortableSourceLifecycleRejection: UInt32, Equatable, Sendable {
    case alreadyRunning = 1
    case generationExhausted = 2
}

public enum PortableSourceLifecycleEvent: Equatable, Sendable {
    case startRequested
    case stopRequested
    case stopDrained(generation: UInt64)
}

public enum PortableSourceLifecycleEffect: Equatable, Sendable {
    case startDrivers(generation: UInt64)
    case stopDrivers(generation: UInt64)
    case stopped(generation: UInt64?)
    case rejected(reason: PortableSourceLifecycleRejection, generation: UInt64?)
}

public struct PortableSourceLifecycleSnapshot: Equatable, Sendable {
    public let phase: PortableSourceLifecyclePhase
    public let activeGeneration: UInt64?
    public let lastGeneration: UInt64

    public init(
        phase: PortableSourceLifecyclePhase,
        activeGeneration: UInt64?,
        lastGeneration: UInt64
    ) {
        self.phase = phase
        self.activeGeneration = activeGeneration
        self.lastGeneration = lastGeneration
    }
}

/// One serialized owner for source/capture lifecycle decisions. The runtime owns no capture,
/// encoder, queue, timer, frame, or callback; callers execute the returned driver effects.
public final class PortableSourceLifecycleRuntime {
    public static var usesPortableCore: Bool {
        true
    }

    private var handle: OpaquePointer?

    public init(firstGeneration: UInt64 = 1) {
        precondition(firstGeneration != 0)
        precondition(
            sc_mac_rust_source_lifecycle_active_marker() == UInt32(SC_API_VERSION_V1),
            "Rust source lifecycle ABI version mismatch"
        )
        var config = ScSourceLifecycleConfigV1()
        config.struct_size = UInt32(MemoryLayout<ScSourceLifecycleConfigV1>.size)
        config.api_version = UInt32(SC_API_VERSION_V1)
        config.first_generation = firstGeneration
        config.reserved = 0
        var created: OpaquePointer?
        requireOK(sc_source_lifecycle_new_v1(&config, &created), operation: "create")
        guard let created else { preconditionFailure("Rust source lifecycle returned no handle") }
        handle = created
    }

    deinit {
        if let handle { requireOK(sc_source_lifecycle_free_v1(handle), operation: "free") }
    }

    public func apply(_ event: PortableSourceLifecycleEvent) -> PortableSourceLifecycleEffect? {
        guard let handle else { preconditionFailure("Rust source lifecycle handle is unavailable") }
        var input = Self.encode(event)
        var output = ScSourceLifecycleEffectV1()
        var count: UInt32 = 0
        requireOK(
            sc_source_lifecycle_apply_v1(
                handle,
                &input,
                &output,
                UInt32(SC_SOURCE_LIFECYCLE_MAX_EFFECTS),
                &count
            ),
            operation: "apply"
        )
        precondition(count <= UInt32(SC_SOURCE_LIFECYCLE_MAX_EFFECTS))
        return count == 0 ? nil : Self.decode(output)
    }

    public func acceptsCallback(generation: UInt64) -> Bool {
        precondition(generation != 0)
        guard let handle else { preconditionFailure("Rust source lifecycle handle is unavailable") }
        var accepted: UInt32 = 0
        requireOK(
            sc_source_lifecycle_accepts_callback_v1(handle, generation, &accepted),
            operation: "accept callback"
        )
        precondition(accepted == 0 || accepted == 1)
        return accepted == 1
    }

    public func snapshot() -> PortableSourceLifecycleSnapshot {
        guard let handle else { preconditionFailure("Rust source lifecycle handle is unavailable") }
        var output = ScSourceLifecycleSnapshotV1()
        output.struct_size = UInt32(MemoryLayout<ScSourceLifecycleSnapshotV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        requireOK(sc_source_lifecycle_snapshot_v1(handle, &output), operation: "snapshot")
        return Self.decode(output)
    }
}

private extension PortableSourceLifecycleRuntime {
    static func encode(_ event: PortableSourceLifecycleEvent) -> ScSourceLifecycleEventV1 {
        var output = ScSourceLifecycleEventV1()
        output.struct_size = UInt32(MemoryLayout<ScSourceLifecycleEventV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        switch event {
        case .startRequested:
            output.type = UInt32(SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED)
        case .stopRequested:
            output.type = UInt32(SC_SOURCE_LIFECYCLE_EVENT_STOP_REQUESTED)
        case .stopDrained(let generation):
            precondition(generation != 0)
            output.type = UInt32(SC_SOURCE_LIFECYCLE_EVENT_STOP_DRAINED)
            output.generation = generation
        }
        return output
    }

    static func decode(_ input: ScSourceLifecycleEffectV1) -> PortableSourceLifecycleEffect {
        precondition(input.struct_size == MemoryLayout<ScSourceLifecycleEffectV1>.size)
        precondition(input.api_version == UInt32(SC_API_VERSION_V1))
        precondition(input.reserved == 0)
        switch input.type {
        case UInt32(SC_SOURCE_LIFECYCLE_EFFECT_START_DRIVERS):
            precondition(input.rejection == UInt32(SC_SOURCE_LIFECYCLE_REJECTION_NONE))
            precondition(input.generation != 0)
            return .startDrivers(generation: input.generation)
        case UInt32(SC_SOURCE_LIFECYCLE_EFFECT_STOP_DRIVERS):
            precondition(input.rejection == UInt32(SC_SOURCE_LIFECYCLE_REJECTION_NONE))
            precondition(input.generation != 0)
            return .stopDrivers(generation: input.generation)
        case UInt32(SC_SOURCE_LIFECYCLE_EFFECT_STOPPED):
            precondition(input.rejection == UInt32(SC_SOURCE_LIFECYCLE_REJECTION_NONE))
            return .stopped(generation: input.generation == 0 ? nil : input.generation)
        case UInt32(SC_SOURCE_LIFECYCLE_EFFECT_REJECTED):
            guard let reason = PortableSourceLifecycleRejection(rawValue: input.rejection) else {
                preconditionFailure("Rust source lifecycle returned an unknown rejection")
            }
            if reason == .alreadyRunning { precondition(input.generation != 0) }
            if reason == .generationExhausted { precondition(input.generation == 0) }
            return .rejected(
                reason: reason,
                generation: input.generation == 0 ? nil : input.generation
            )
        default:
            preconditionFailure("Rust source lifecycle returned an unknown effect")
        }
    }

    static func decode(_ input: ScSourceLifecycleSnapshotV1) -> PortableSourceLifecycleSnapshot {
        precondition(input.struct_size == MemoryLayout<ScSourceLifecycleSnapshotV1>.size)
        precondition(input.api_version == UInt32(SC_API_VERSION_V1))
        precondition(input.reserved0 == 0 && input.reserved == 0)
        guard let phase = PortableSourceLifecyclePhase(rawValue: input.phase) else {
            preconditionFailure("Rust source lifecycle returned an unknown phase")
        }
        let active = input.active_generation == 0 ? nil : input.active_generation
        switch phase {
        case .running, .stopping:
            precondition(active != nil && active == input.last_generation)
        case .idle, .stopped:
            precondition(active == nil)
        }
        return PortableSourceLifecycleSnapshot(
            phase: phase,
            activeGeneration: active,
            lastGeneration: input.last_generation
        )
    }

    static func requireOK(_ status: ScStatus, operation: StaticString) {
        precondition(status == SC_OK, "Rust source lifecycle \(operation) failed with status \(status)")
    }

    func requireOK(_ status: ScStatus, operation: StaticString) {
        Self.requireOK(status, operation: operation)
    }
}
