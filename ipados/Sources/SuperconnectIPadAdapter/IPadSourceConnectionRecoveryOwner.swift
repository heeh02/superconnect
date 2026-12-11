import Foundation
import Network

func ipadosSourceShouldObserveEndpoint(
    _ selectedEndpoint: NWEndpoint,
    pathAvailable: Bool?,
    discoveredEndpoints: [NWEndpoint]
) -> Bool {
    guard pathAvailable == true else { return false }
    if case .hostPort = selectedEndpoint { return true }
    return discoveredEndpoints.contains { $0 == selectedEndpoint }
}

enum IPadSourceConnectionFailure: UInt32, Sendable {
    case networkDown = 1
    case networkUnreachable = 2
    case pathLost = 3
    case addressChanged = 4
    case timeout = 5
    case authenticationRejected = 6
    case protocolIncompatible = 7
    case userCancelled = 8
}

enum IPadSourceConnectionRoute: Sendable { case preferred, defaultRoute }

enum IPadSourceConnectionRecoveryEffect: Equatable, Sendable {
    case refreshDiscovery(generation: UInt64)
    case waitForPath(afterGeneration: UInt64)
    case dial(attempt: UInt64, endpoint: UInt64, route: IPadSourceConnectionRoute)
    case cancelAttempt(UInt64)
    case armTimer(token: UInt64, recoveryWindow: Bool, delayMS: UInt64)
    case cancelTimer(UInt64)
    case closeSession(UInt64)
    case recovering(reason: UInt32)
    case connected(session: UInt64)
    case terminal(reason: UInt32)
}

struct IPadSourceConnectionRecoverySnapshot: Equatable, Sendable {
    let phase: UInt32
    let discoveryGeneration: UInt64?
    let attempt: UInt64?
    let session: UInt64?
}

enum IPadSourceConnectionRecoveryError: Error {
    case invalidConfiguration
    case coreFailure(Int32)
    case malformedEffect
}

/// Serialized, value-only owner of the canonical Rust connection-recovery reducer.
/// Network.framework endpoints, sockets and timers remain explicit platform effects.
final class IPadSourceConnectionRecoveryOwner {
    private var handle: OpaquePointer?

    init(firstRequestID: UInt64) throws {
        guard firstRequestID != 0 else {
            throw IPadSourceConnectionRecoveryError.invalidConfiguration
        }
        var config = ScConnectionRecoveryConfigV1()
        config.struct_size = UInt32(MemoryLayout<ScConnectionRecoveryConfigV1>.size)
        config.api_version = UInt32(SC_API_VERSION_V1)
        let delays: [UInt64] = [250, 500, 1_000]
        config.retry_delay_count = UInt32(delays.count)
        config.recovery_window_ms = 120_000
        config.first_request_id = firstRequestID
        withUnsafeMutableBytes(of: &config.retry_delays_ms) { bytes in
            let values = bytes.bindMemory(to: UInt64.self)
            for (index, delay) in delays.enumerated() { values[index] = delay }
        }
        let status = sc_connection_recovery_new_v1(&config, &handle)
        guard status == SC_OK, handle != nil else {
            throw IPadSourceConnectionRecoveryError.coreFailure(status)
        }
    }

    deinit {
        if let handle { precondition(sc_connection_recovery_free_v1(handle) == SC_OK) }
    }

    func start() throws -> [IPadSourceConnectionRecoveryEffect] {
        try apply(type: UInt32(SC_CONNECTION_EVENT_START))
    }

    func pathChanged(generation: UInt64, available: Bool) throws
        -> [IPadSourceConnectionRecoveryEffect] {
        try apply(
            type: UInt32(SC_CONNECTION_EVENT_PATH_CHANGED),
            value: available
                ? UInt32(SC_CONNECTION_PATH_AVAILABLE_WITH_DEFAULT)
                : UInt32(SC_CONNECTION_PATH_UNAVAILABLE),
            generation: generation)
    }

    func endpointObserved(generation: UInt64, endpoint: UInt64) throws
        -> [IPadSourceConnectionRecoveryEffect] {
        try apply(type: UInt32(SC_CONNECTION_EVENT_ENDPOINT_OBSERVED),
                  generation: generation, endpoint: endpoint)
    }

    func dialStarted(attempt: UInt64) throws -> [IPadSourceConnectionRecoveryEffect] {
        try apply(type: UInt32(SC_CONNECTION_EVENT_DIAL_STARTED), attempt: attempt)
    }

    func dialFailed(attempt: UInt64, failure: IPadSourceConnectionFailure) throws
        -> [IPadSourceConnectionRecoveryEffect] {
        try apply(type: UInt32(SC_CONNECTION_EVENT_DIAL_FAILED), value: failure.rawValue,
                  attempt: attempt)
    }

    func dialSucceeded(attempt: UInt64) throws -> [IPadSourceConnectionRecoveryEffect] {
        try apply(type: UInt32(SC_CONNECTION_EVENT_DIAL_SUCCEEDED), attempt: attempt)
    }

    func connectionLost(session: UInt64, failure: IPadSourceConnectionFailure) throws
        -> [IPadSourceConnectionRecoveryEffect] {
        try apply(type: UInt32(SC_CONNECTION_EVENT_CONNECTION_LOST), value: failure.rawValue,
                  session: session)
    }

    func timerFired(_ token: UInt64) throws -> [IPadSourceConnectionRecoveryEffect] {
        try apply(type: UInt32(SC_CONNECTION_EVENT_TIMER_FIRED), timer: token)
    }

    func userDisconnected() throws -> [IPadSourceConnectionRecoveryEffect] {
        try apply(type: UInt32(SC_CONNECTION_EVENT_USER_DISCONNECTED))
    }

    func snapshot() throws -> IPadSourceConnectionRecoverySnapshot {
        guard let handle else { throw IPadSourceConnectionRecoveryError.invalidConfiguration }
        var value = ScConnectionRecoverySnapshotV1()
        value.struct_size = UInt32(MemoryLayout<ScConnectionRecoverySnapshotV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        let status = sc_connection_recovery_snapshot_v1(handle, &value)
        guard status == SC_OK, value.reserved == 0 else {
            throw IPadSourceConnectionRecoveryError.coreFailure(status)
        }
        return .init(
            phase: value.phase,
            discoveryGeneration: Self.nonzero(value.discovery_generation),
            attempt: Self.nonzero(value.attempt_id),
            session: Self.nonzero(value.session_generation))
    }

    private func apply(
        type: UInt32, value: UInt32 = 0, generation: UInt64 = 0,
        endpoint: UInt64 = 0, attempt: UInt64 = 0, timer: UInt64 = 0,
        session: UInt64 = 0
    ) throws -> [IPadSourceConnectionRecoveryEffect] {
        guard let handle else { throw IPadSourceConnectionRecoveryError.invalidConfiguration }
        var event = ScConnectionRecoveryEventV1()
        event.struct_size = UInt32(MemoryLayout<ScConnectionRecoveryEventV1>.size)
        event.api_version = UInt32(SC_API_VERSION_V1)
        event.type = type; event.value = value; event.generation = generation
        event.endpoint_id = endpoint; event.attempt_id = attempt
        event.timer_token = timer; event.session_generation = session
        var output = Array(
            repeating: ScConnectionRecoveryEffectV1(),
            count: Int(SC_CONNECTION_MAX_EFFECTS))
        var count: UInt32 = 0
        let status = output.withUnsafeMutableBufferPointer { buffer in
            sc_connection_recovery_apply_v1(
                handle, &event, buffer.baseAddress, UInt32(buffer.count), &count)
        }
        guard status == SC_OK, count <= output.count else {
            throw IPadSourceConnectionRecoveryError.coreFailure(status)
        }
        return try output.prefix(Int(count)).map(Self.effect)
    }

    private static func effect(
        _ value: ScConnectionRecoveryEffectV1
    ) throws -> IPadSourceConnectionRecoveryEffect {
        guard value.reserved == 0 else { throw IPadSourceConnectionRecoveryError.malformedEffect }
        switch value.type {
        case UInt32(SC_CONNECTION_EFFECT_REFRESH_DISCOVERY):
            return .refreshDiscovery(generation: value.generation)
        case UInt32(SC_CONNECTION_EFFECT_WAIT_FOR_PATH):
            return .waitForPath(afterGeneration: value.generation)
        case UInt32(SC_CONNECTION_EFFECT_DIAL):
            let route: IPadSourceConnectionRoute
            if value.value == UInt32(SC_CONNECTION_ROUTE_PREFERRED) { route = .preferred }
            else if value.value == UInt32(SC_CONNECTION_ROUTE_DEFAULT) { route = .defaultRoute }
            else { throw IPadSourceConnectionRecoveryError.malformedEffect }
            return .dial(attempt: value.attempt_id, endpoint: value.endpoint_id, route: route)
        case UInt32(SC_CONNECTION_EFFECT_CANCEL_ATTEMPT): return .cancelAttempt(value.attempt_id)
        case UInt32(SC_CONNECTION_EFFECT_ARM_TIMER):
            guard value.value == UInt32(SC_CONNECTION_TIMER_RETRY)
                    || value.value == UInt32(SC_CONNECTION_TIMER_RECOVERY_WINDOW) else {
                throw IPadSourceConnectionRecoveryError.malformedEffect
            }
            return .armTimer(
                token: value.timer_token,
                recoveryWindow: value.value == UInt32(SC_CONNECTION_TIMER_RECOVERY_WINDOW),
                delayMS: value.delay_ms)
        case UInt32(SC_CONNECTION_EFFECT_CANCEL_TIMER): return .cancelTimer(value.timer_token)
        case UInt32(SC_CONNECTION_EFFECT_CLOSE_SESSION):
            return .closeSession(value.session_generation)
        case UInt32(SC_CONNECTION_EFFECT_NOTIFY_RECOVERING):
            return .recovering(reason: value.value)
        case UInt32(SC_CONNECTION_EFFECT_NOTIFY_CONNECTED):
            return .connected(session: value.session_generation)
        case UInt32(SC_CONNECTION_EFFECT_NOTIFY_TERMINAL):
            return .terminal(reason: value.value)
        default: throw IPadSourceConnectionRecoveryError.malformedEffect
        }
    }

    private static func nonzero(_ value: UInt64) -> UInt64? { value == 0 ? nil : value }
}
