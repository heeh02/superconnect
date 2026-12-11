import Foundation
import SuperconnectCoreFFI

public enum PortableInputOwnershipState: UInt32, Equatable, Sendable {
    case local = 0
    case arming = 1
    case remote = 2
    case releasing = 3
}

public enum PortableInputKind: UInt32, Equatable, Sendable {
    case key = 1
    case pointer = 2
}

public enum PortableInputResetOutcome: UInt32, Equatable, Sendable {
    case sent = 1
    case transportUnavailable = 2
}

public enum PortableInputOwnershipEvent: Equatable, Sendable {
    case begin(generation: UInt64)
    case driverReady(generation: UInt64, driverOperationID: UInt64)
    case driverFailed(generation: UInt64, driverOperationID: UInt64)
    case input(generation: UInt64, sequence: UInt64, kind: PortableInputKind)
    case escapeGesture(generation: UInt64)
    case releaseRequested(generation: UInt64)
    case connectionLost(generation: UInt64)
    case driverReleased(generation: UInt64, driverOperationID: UInt64)
    case resetSendSettled(
        generation: UInt64,
        remoteResetID: UInt64,
        outcome: PortableInputResetOutcome
    )
}

public enum PortableInputOwnershipEffect: Equatable, Sendable {
    case installDriver(generation: UInt64, driverOperationID: UInt64)
    case forwardInput(generation: UInt64, sequence: UInt64, kind: PortableInputKind)
    case sendRemoteReset(generation: UInt64, remoteResetID: UInt64)
    case releaseDriver(generation: UInt64, driverOperationID: UInt64)
    case ownershipChanged(generation: UInt64, state: PortableInputOwnershipState)
    case fatal(generation: UInt64?, reason: UInt32)
}

public struct PortableInputOwnershipSnapshot: Equatable, Sendable {
    public let state: PortableInputOwnershipState
    public let generation: UInt64?

    public init(state: PortableInputOwnershipState, generation: UInt64?) {
        self.state = state
        self.generation = generation
    }
}

/// Single-owner typed projection of `ScInputOwnership`. It owns no CGEvent hook or transport.
/// Shipping Mac products compile the Rust-backed body; the compatibility package fails closed.
public final class PortableInputOwnershipRuntime {
    public static var usesPortableCore: Bool {
        true
    }

    private var handle: OpaquePointer?

    public init(firstActionID: UInt64 = 1) {
        precondition(firstActionID != 0)
        precondition(
            sc_mac_rust_input_ownership_active_marker() == UInt32(SC_API_VERSION_V1),
            "Rust input ownership ABI version mismatch"
        )
        var config = ScInputOwnershipConfigV1()
        config.struct_size = UInt32(MemoryLayout<ScInputOwnershipConfigV1>.size)
        config.api_version = UInt32(SC_API_VERSION_V1)
        config.first_action_id = firstActionID
        config.reserved = 0
        var created: OpaquePointer?
        requireOK(sc_input_ownership_new_v1(&config, &created), operation: "create")
        guard let created else { preconditionFailure("Rust input ownership returned no handle") }
        handle = created
    }

    deinit {
        if let handle { requireOK(sc_input_ownership_free_v1(handle), operation: "free") }
    }

    public func apply(_ event: PortableInputOwnershipEvent) -> [PortableInputOwnershipEffect] {
        guard let handle else { preconditionFailure("Rust input ownership handle is unavailable") }
        var input = encode(event)
        var output = Array(
            repeating: ScInputOwnershipEffectV1(),
            count: Int(SC_INPUT_OWNERSHIP_MAX_EFFECTS)
        )
        var count: UInt32 = 0
        let status = output.withUnsafeMutableBufferPointer { effects in
            sc_input_ownership_apply_v1(
                handle,
                &input,
                effects.baseAddress,
                UInt32(effects.count),
                &count
            )
        }
        requireOK(status, operation: "apply")
        precondition(Int(count) <= output.count)
        return output.prefix(Int(count)).map(decode)
    }

    public func snapshot() -> PortableInputOwnershipSnapshot {
        guard let handle else { preconditionFailure("Rust input ownership handle is unavailable") }
        var output = ScInputOwnershipSnapshotV1()
        output.struct_size = UInt32(MemoryLayout<ScInputOwnershipSnapshotV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        requireOK(sc_input_ownership_snapshot_v1(handle, &output), operation: "snapshot")
        guard let state = PortableInputOwnershipState(rawValue: output.state) else {
            preconditionFailure("Rust input ownership returned an unknown state")
        }
        return PortableInputOwnershipSnapshot(
            state: state,
            generation: output.active_generation == 0 ? nil : output.active_generation
        )
    }
}

private extension PortableInputOwnershipRuntime {
    func encode(_ event: PortableInputOwnershipEvent) -> ScInputOwnershipEventV1 {
        var value = ScInputOwnershipEventV1()
        value.struct_size = UInt32(MemoryLayout<ScInputOwnershipEventV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        value.reserved = 0
        switch event {
        case .begin(let generation):
            value.type = UInt32(SC_INPUT_OWNERSHIP_EVENT_BEGIN)
            value.generation = generation
        case .driverReady(let generation, let driverOperationID):
            value.type = UInt32(SC_INPUT_OWNERSHIP_EVENT_DRIVER_READY)
            value.generation = generation
            value.driver_operation_id = driverOperationID
        case .driverFailed(let generation, let driverOperationID):
            value.type = UInt32(SC_INPUT_OWNERSHIP_EVENT_DRIVER_FAILED)
            value.generation = generation
            value.driver_operation_id = driverOperationID
        case .input(let generation, let sequence, let kind):
            value.type = UInt32(SC_INPUT_OWNERSHIP_EVENT_INPUT)
            value.value = kind.rawValue
            value.generation = generation
            value.sequence = sequence
        case .escapeGesture(let generation):
            value.type = UInt32(SC_INPUT_OWNERSHIP_EVENT_ESCAPE_GESTURE)
            value.generation = generation
        case .releaseRequested(let generation):
            value.type = UInt32(SC_INPUT_OWNERSHIP_EVENT_RELEASE_REQUESTED)
            value.generation = generation
        case .connectionLost(let generation):
            value.type = UInt32(SC_INPUT_OWNERSHIP_EVENT_CONNECTION_LOST)
            value.generation = generation
        case .driverReleased(let generation, let driverOperationID):
            value.type = UInt32(SC_INPUT_OWNERSHIP_EVENT_DRIVER_RELEASED)
            value.generation = generation
            value.driver_operation_id = driverOperationID
        case .resetSendSettled(let generation, let remoteResetID, let outcome):
            value.type = UInt32(SC_INPUT_OWNERSHIP_EVENT_RESET_SEND_SETTLED)
            value.value = outcome.rawValue
            value.generation = generation
            value.remote_reset_id = remoteResetID
        }
        return value
    }

    func decode(_ value: ScInputOwnershipEffectV1) -> PortableInputOwnershipEffect {
        switch value.type {
        case UInt32(SC_INPUT_OWNERSHIP_EFFECT_INSTALL_DRIVER):
            return .installDriver(
                generation: value.generation,
                driverOperationID: value.driver_operation_id
            )
        case UInt32(SC_INPUT_OWNERSHIP_EFFECT_FORWARD_INPUT):
            guard let kind = PortableInputKind(rawValue: value.value) else {
                preconditionFailure("Rust input ownership returned an unknown input kind")
            }
            return .forwardInput(generation: value.generation, sequence: value.sequence, kind: kind)
        case UInt32(SC_INPUT_OWNERSHIP_EFFECT_SEND_REMOTE_RESET):
            return .sendRemoteReset(generation: value.generation, remoteResetID: value.remote_reset_id)
        case UInt32(SC_INPUT_OWNERSHIP_EFFECT_RELEASE_DRIVER):
            return .releaseDriver(
                generation: value.generation,
                driverOperationID: value.driver_operation_id
            )
        case UInt32(SC_INPUT_OWNERSHIP_EFFECT_OWNERSHIP_CHANGED):
            guard let state = PortableInputOwnershipState(rawValue: value.value) else {
                preconditionFailure("Rust input ownership returned an unknown state")
            }
            return .ownershipChanged(generation: value.generation, state: state)
        case UInt32(SC_INPUT_OWNERSHIP_EFFECT_FATAL):
            return .fatal(
                generation: value.generation == 0 ? nil : value.generation,
                reason: value.value
            )
        default:
            preconditionFailure("Rust input ownership returned an unknown effect")
        }
    }

    static func requireOK(_ status: ScStatus, operation: StaticString) {
        precondition(status == SC_OK, "Rust input ownership \(operation) failed with status \(status)")
    }

    func requireOK(_ status: ScStatus, operation: StaticString) {
        Self.requireOK(status, operation: operation)
    }
}
