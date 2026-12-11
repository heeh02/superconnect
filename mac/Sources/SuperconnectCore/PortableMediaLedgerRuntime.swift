import Foundation
import SuperconnectCoreFFI

public enum PortableMediaDropReason: UInt32, CaseIterable, Equatable, Sendable {
    case deadlineMissed = 1
    case backpressure
    case invalidAccessUnit
    case routeUnavailable
    case staleProducer
    case superseded
    case policy
    case ledgerCapacity
    case sessionReset
    case reconfigured
    case disconnected
    case identifierExhausted
}

public enum PortableMediaTerminal: Equatable, Sendable {
    case reliableSubmitted
    case auxiliarySubmitted
    case dropped(PortableMediaDropReason)
}

public enum PortableMediaGenerationChange: UInt32, Equatable, Sendable {
    case sessionReset = 1
    case reconfigured
    case disconnected
}

public enum PortableMediaReducerError: UInt32, Equatable, Sendable {
    case staleGeneration = 1
    case unknownToken
    case duplicateTerminal
    case inactiveGeneration
    case counterExhausted
    case ledgerFaulted
    case internalCapacityInvariant
}

public struct PortableMediaTicket: Equatable, Sendable {
    public let generation: UInt64
    public let token: UInt64

    public init(generation: UInt64, token: UInt64) {
        self.generation = generation
        self.token = token
    }
}

public enum PortableMediaAllocation: Equatable, Sendable {
    case pending(PortableMediaTicket)
    case dropped(token: UInt64?, reason: PortableMediaDropReason)
    case rejected(PortableMediaReducerError)
}

public enum PortableMediaTerminalResult: Equatable, Sendable {
    case recorded(PortableMediaTerminal)
    case rejected(PortableMediaReducerError)
}

public enum PortableMediaGenerationResult: Equatable, Sendable {
    case advanced(previous: UInt64, current: UInt64, droppedPending: UInt64)
    case rejected(PortableMediaReducerError)
}

public struct PortableMediaLedgerSnapshot: Equatable, Sendable {
    public let generation: UInt64
    public let active: Bool
    public let faulted: Bool
    public let encoded: UInt64
    public let reliableSubmitted: UInt64
    public let auxiliarySubmitted: UInt64
    public let dropped: UInt64
    public let pending: UInt64
    public let oldestPendingEncodedAt: UInt64?

    public var isConserved: Bool {
        encoded == reliableSubmitted + auxiliarySubmitted + dropped + pending
    }

    public var isQuiescent: Bool { pending == 0 }
}

public enum PortableMediaLedgerError: Error, Equatable {
    case unavailable
    case invalidConfiguration
    case coreFailure(Int32)
    case malformedOutcome
}

/// Value-only binding for `ScMediaLedger`. The core owns identities and conservation counters;
/// callers retain all Data, VideoToolbox, Network.framework, queues and callbacks. Access must be
/// serialized by the platform owner.
public final class PortableMediaLedgerRuntime {
    public static var usesPortableCore: Bool {
        true
    }

    public static var hasActiveABI: Bool {
        sc_mac_rust_media_ledger_active_marker() == UInt32(SC_API_VERSION_V1)
    }

    private var handle: OpaquePointer?

    public init(maxPending: UInt32 = 256, generation: UInt64, firstToken: UInt64 = 1) throws {
        guard maxPending > 0, maxPending <= 256, generation != 0, firstToken != 0 else {
            throw PortableMediaLedgerError.invalidConfiguration
        }
        guard Self.hasActiveABI else { throw PortableMediaLedgerError.unavailable }
        var config = ScMediaLedgerConfigV1()
        config.struct_size = UInt32(MemoryLayout<ScMediaLedgerConfigV1>.size)
        config.api_version = UInt32(SC_API_VERSION_V1)
        config.max_pending = maxPending
        config.stream_generation = generation
        config.first_token = firstToken
        let status = sc_media_ledger_new_v1(&config, &handle)
        guard status == SC_OK, handle != nil else { throw Self.failure(status) }
    }

    deinit {
        if let handle { precondition(sc_media_ledger_free_v1(handle) == SC_OK) }
    }

    public func recordEncoded(
        generation: UInt64,
        sourceFrameID: UInt64,
        encodedBytes: UInt64,
        encodedAt: UInt64
    ) throws -> PortableMediaAllocation {
        var event = Self.event(type: UInt32(SC_MEDIA_LEDGER_EVENT_ENCODED))
        event.stream_generation = generation
        event.source_frame_id = sourceFrameID
        event.encoded_bytes = encodedBytes
        event.encoded_at = encodedAt
        let outcome = try apply(&event)
        switch outcome.type {
        case UInt32(SC_MEDIA_LEDGER_OUTCOME_ENCODED_PENDING):
            guard outcome.token != 0 else { throw PortableMediaLedgerError.malformedOutcome }
            return .pending(PortableMediaTicket(generation: generation, token: outcome.token))
        case UInt32(SC_MEDIA_LEDGER_OUTCOME_ENCODED_DROPPED):
            guard let reason = PortableMediaDropReason(rawValue: outcome.drop_reason) else {
                throw PortableMediaLedgerError.malformedOutcome
            }
            return .dropped(token: outcome.token == 0 ? nil : outcome.token, reason: reason)
        case UInt32(SC_MEDIA_LEDGER_OUTCOME_ERROR):
            return .rejected(try Self.reducerError(outcome.error))
        default:
            throw PortableMediaLedgerError.malformedOutcome
        }
    }

    public func recordTerminal(
        _ terminal: PortableMediaTerminal,
        ticket: PortableMediaTicket
    ) throws -> PortableMediaTerminalResult {
        var event = Self.event(type: UInt32(SC_MEDIA_LEDGER_EVENT_TERMINAL))
        event.stream_generation = ticket.generation
        event.token = ticket.token
        switch terminal {
        case .reliableSubmitted:
            event.terminal = UInt32(SC_MEDIA_LEDGER_TERMINAL_RELIABLE_SUBMITTED)
        case .auxiliarySubmitted:
            event.terminal = UInt32(SC_MEDIA_LEDGER_TERMINAL_AUXILIARY_SUBMITTED)
        case .dropped(let reason):
            event.terminal = UInt32(SC_MEDIA_LEDGER_TERMINAL_DROPPED)
            event.drop_reason = reason.rawValue
        }
        let outcome = try apply(&event)
        switch outcome.type {
        case UInt32(SC_MEDIA_LEDGER_OUTCOME_TERMINAL_RECORDED):
            return .recorded(terminal)
        case UInt32(SC_MEDIA_LEDGER_OUTCOME_ERROR):
            return .rejected(try Self.reducerError(outcome.error))
        default:
            throw PortableMediaLedgerError.malformedOutcome
        }
    }

    public func changeGeneration(
        to generation: UInt64,
        cause: PortableMediaGenerationChange
    ) throws -> PortableMediaGenerationResult {
        var event = Self.event(type: UInt32(SC_MEDIA_LEDGER_EVENT_GENERATION_CHANGED))
        event.stream_generation = generation
        event.generation_change = cause.rawValue
        let outcome = try apply(&event)
        switch outcome.type {
        case UInt32(SC_MEDIA_LEDGER_OUTCOME_GENERATION_ADVANCED):
            return .advanced(
                previous: outcome.previous_generation,
                current: outcome.stream_generation,
                droppedPending: outcome.dropped_pending
            )
        case UInt32(SC_MEDIA_LEDGER_OUTCOME_ERROR):
            return .rejected(try Self.reducerError(outcome.error))
        default:
            throw PortableMediaLedgerError.malformedOutcome
        }
    }

    public func snapshot() throws -> PortableMediaLedgerSnapshot {
        var value = ScMediaLedgerSnapshotV1()
        value.struct_size = UInt32(MemoryLayout<ScMediaLedgerSnapshotV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        let status = sc_media_ledger_snapshot_v1(handle, &value)
        guard status == SC_OK else { throw Self.failure(status) }
        return PortableMediaLedgerSnapshot(
            generation: value.stream_generation,
            active: value.active != 0,
            faulted: value.faulted != 0,
            encoded: value.encoded,
            reliableSubmitted: value.reliable_submitted,
            auxiliarySubmitted: value.auxiliary_submitted,
            dropped: value.dropped,
            pending: value.pending,
            oldestPendingEncodedAt: value.oldest_pending_present == 0
                ? nil : value.oldest_pending_encoded_at
        )
    }

    public func droppedCount(for reason: PortableMediaDropReason) throws -> UInt64 {
        var count: UInt64 = 0
        let status = sc_media_ledger_dropped_for_v1(handle, reason.rawValue, &count)
        guard status == SC_OK else { throw Self.failure(status) }
        return count
    }
}

private extension PortableMediaLedgerRuntime {
    static func event(type: UInt32) -> ScMediaLedgerEventV1 {
        var value = ScMediaLedgerEventV1()
        value.struct_size = UInt32(MemoryLayout<ScMediaLedgerEventV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        value.type = type
        return value
    }

    func apply(_ event: inout ScMediaLedgerEventV1) throws -> ScMediaLedgerOutcomeV1 {
        var outcome = ScMediaLedgerOutcomeV1()
        outcome.struct_size = UInt32(MemoryLayout<ScMediaLedgerOutcomeV1>.size)
        outcome.api_version = UInt32(SC_API_VERSION_V1)
        let status = sc_media_ledger_apply_v1(handle, &event, &outcome)
        guard status == SC_OK else { throw Self.failure(status) }
        return outcome
    }

    static func reducerError(_ raw: UInt32) throws -> PortableMediaReducerError {
        guard let error = PortableMediaReducerError(rawValue: raw) else {
            throw PortableMediaLedgerError.malformedOutcome
        }
        return error
    }

    static func failure(_ status: ScStatus) -> PortableMediaLedgerError {
        .coreFailure(Int32(status))
    }
}
