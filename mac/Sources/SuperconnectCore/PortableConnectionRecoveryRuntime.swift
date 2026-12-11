import Foundation
import SuperconnectCoreFFI

public enum PortableConnectionPathState: Equatable {
    case unavailable
    case available(defaultRouteReady: Bool)
}

public enum PortableConnectionFailure: Equatable {
    case networkDown
    case networkUnreachable
    case pathLost
    case addressChanged
    case timeout
    case authenticationRejected
    case protocolIncompatible
    case userCancelled
}

public enum PortableConnectionRoute: Equatable {
    case preferred
    case defaultRoute
}

public enum PortableConnectionTimerKind: Equatable {
    case retry
    case recoveryWindow
}

public enum PortableConnectionRecoveryReason: UInt32, Equatable {
    case initialConnect = 1
    case pathUnavailable
    case pathRestored
    case networkDown
    case networkUnreachable
    case pathLost
    case addressChanged
    case timeout
    case heartbeatExpired
}

public enum PortableConnectionTerminalReason: UInt32, Equatable {
    case authenticationRejected = 1
    case protocolIncompatible
    case userCancelled
    case recoveryWindowExpired
    case identifierSpaceExhausted
}

public enum PortableConnectionRecoveryEvent: Equatable {
    case start
    case pathChanged(generation: UInt64, state: PortableConnectionPathState)
    case endpointObserved(generation: UInt64, endpointID: UInt64)
    case discoveryUnavailable(generation: UInt64)
    case dialStarted(attemptID: UInt64)
    case dialFailed(attemptID: UInt64, failure: PortableConnectionFailure)
    case dialSucceeded(attemptID: UInt64)
    case timerFired(token: UInt64)
    case heartbeatExpired(sessionGeneration: UInt64)
    case connectionLost(sessionGeneration: UInt64, failure: PortableConnectionFailure)
    case userDisconnected
}

public enum PortableConnectionRecoveryEffect: Equatable {
    case refreshDiscovery(generation: UInt64)
    case waitForPath(afterGeneration: UInt64)
    case dial(attemptID: UInt64, endpointID: UInt64, route: PortableConnectionRoute)
    case cancelAttempt(attemptID: UInt64)
    case armTimer(token: UInt64, kind: PortableConnectionTimerKind, delayMs: UInt64)
    case cancelTimer(token: UInt64)
    case closeSession(sessionGeneration: UInt64)
    case notifyRecovering(reason: PortableConnectionRecoveryReason)
    case notifyConnected(sessionGeneration: UInt64)
    case notifyTerminal(reason: PortableConnectionTerminalReason)
}

public struct PortableConnectionRecoverySnapshot: Equatable {
    public let phase: UInt32
    public let pathGeneration: UInt64
    public let discoveryGeneration: UInt64?
    public let endpointID: UInt64?
    public let attemptID: UInt64?
    public let retryTimerToken: UInt64?
    public let recoveryTimerToken: UInt64?
    public let sessionGeneration: UInt64?
}

public enum PortableConnectionRecoveryError: Error {
    case invalidConfiguration
    case coreFailure(ScStatus)
    case malformedEffect
}

/// Thin value-only binding for the universal Rust connection reducer. It owns no socket,
/// endpoint, Network.framework object, timer, or callback. Callers serialize access.
public final class PortableConnectionRecoveryRuntime {
    private var handle: OpaquePointer?

    public static var hasActiveABI: Bool {
        sc_mac_rust_connection_recovery_active_marker() == UInt32(SC_API_VERSION_V1)
    }

    public init(
        retryDelaysMs: [UInt64] = [250, 500, 1_000, 2_000, 5_000, 10_000],
        recoveryWindowMs: UInt64 = 120_000,
        firstRequestID: UInt64
    ) throws {
        guard !retryDelaysMs.isEmpty,
              retryDelaysMs.count <= Int(SC_CONNECTION_MAX_BACKOFF_STEPS),
              firstRequestID != 0 else {
            throw PortableConnectionRecoveryError.invalidConfiguration
        }
        var config = ScConnectionRecoveryConfigV1()
        config.struct_size = UInt32(MemoryLayout<ScConnectionRecoveryConfigV1>.size)
        config.api_version = UInt32(SC_API_VERSION_V1)
        config.retry_delay_count = UInt32(retryDelaysMs.count)
        config.recovery_window_ms = recoveryWindowMs
        config.first_request_id = firstRequestID
        withUnsafeMutableBytes(of: &config.retry_delays_ms) { storage in
            let values = storage.bindMemory(to: UInt64.self)
            for (index, delay) in retryDelaysMs.enumerated() { values[index] = delay }
        }
        let status = sc_connection_recovery_new_v1(&config, &handle)
        guard status == SC_OK, handle != nil else {
            throw PortableConnectionRecoveryError.coreFailure(status)
        }
    }

    deinit {
        if let handle { precondition(sc_connection_recovery_free_v1(handle) == SC_OK) }
    }

    public func apply(
        _ event: PortableConnectionRecoveryEvent
    ) throws -> [PortableConnectionRecoveryEffect] {
        var input = Self.event(event)
        var output = Array(
            repeating: ScConnectionRecoveryEffectV1(),
            count: Int(SC_CONNECTION_MAX_EFFECTS)
        )
        var count: UInt32 = 0
        let status = output.withUnsafeMutableBufferPointer { buffer in
            sc_connection_recovery_apply_v1(
                handle, &input, buffer.baseAddress, UInt32(buffer.count), &count)
        }
        guard status == SC_OK else { throw PortableConnectionRecoveryError.coreFailure(status) }
        guard count <= output.count else { throw PortableConnectionRecoveryError.malformedEffect }
        return try output.prefix(Int(count)).map(Self.effect)
    }

    public func snapshot() throws -> PortableConnectionRecoverySnapshot {
        var output = ScConnectionRecoverySnapshotV1()
        output.struct_size = UInt32(MemoryLayout<ScConnectionRecoverySnapshotV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        let status = sc_connection_recovery_snapshot_v1(handle, &output)
        guard status == SC_OK else { throw PortableConnectionRecoveryError.coreFailure(status) }
        return PortableConnectionRecoverySnapshot(
            phase: output.phase,
            pathGeneration: output.path_generation,
            discoveryGeneration: Self.nonzero(output.discovery_generation),
            endpointID: Self.nonzero(output.endpoint_id),
            attemptID: Self.nonzero(output.attempt_id),
            retryTimerToken: Self.nonzero(output.retry_timer_token),
            recoveryTimerToken: Self.nonzero(output.recovery_timer_token),
            sessionGeneration: Self.nonzero(output.session_generation)
        )
    }
}

private extension PortableConnectionRecoveryRuntime {
    static func event(_ input: PortableConnectionRecoveryEvent) -> ScConnectionRecoveryEventV1 {
        var event = ScConnectionRecoveryEventV1()
        event.struct_size = UInt32(MemoryLayout<ScConnectionRecoveryEventV1>.size)
        event.api_version = UInt32(SC_API_VERSION_V1)
        switch input {
        case .start:
            event.type = UInt32(SC_CONNECTION_EVENT_START)
        case .pathChanged(let generation, let state):
            event.type = UInt32(SC_CONNECTION_EVENT_PATH_CHANGED)
            event.generation = generation
            switch state {
            case .unavailable:
                event.value = UInt32(SC_CONNECTION_PATH_UNAVAILABLE)
            case .available(let defaultReady):
                event.value = UInt32(defaultReady
                    ? SC_CONNECTION_PATH_AVAILABLE_WITH_DEFAULT
                    : SC_CONNECTION_PATH_AVAILABLE_PREFERRED_ONLY)
            }
        case .endpointObserved(let generation, let endpointID):
            event.type = UInt32(SC_CONNECTION_EVENT_ENDPOINT_OBSERVED)
            event.generation = generation
            event.endpoint_id = endpointID
        case .discoveryUnavailable(let generation):
            event.type = UInt32(SC_CONNECTION_EVENT_DISCOVERY_UNAVAILABLE)
            event.generation = generation
        case .dialStarted(let attemptID):
            event.type = UInt32(SC_CONNECTION_EVENT_DIAL_STARTED)
            event.attempt_id = attemptID
        case .dialFailed(let attemptID, let failure):
            event.type = UInt32(SC_CONNECTION_EVENT_DIAL_FAILED)
            event.attempt_id = attemptID
            event.value = failureValue(failure)
        case .dialSucceeded(let attemptID):
            event.type = UInt32(SC_CONNECTION_EVENT_DIAL_SUCCEEDED)
            event.attempt_id = attemptID
        case .timerFired(let token):
            event.type = UInt32(SC_CONNECTION_EVENT_TIMER_FIRED)
            event.timer_token = token
        case .heartbeatExpired(let sessionGeneration):
            event.type = UInt32(SC_CONNECTION_EVENT_HEARTBEAT_EXPIRED)
            event.session_generation = sessionGeneration
        case .connectionLost(let sessionGeneration, let failure):
            event.type = UInt32(SC_CONNECTION_EVENT_CONNECTION_LOST)
            event.session_generation = sessionGeneration
            event.value = failureValue(failure)
        case .userDisconnected:
            event.type = UInt32(SC_CONNECTION_EVENT_USER_DISCONNECTED)
        }
        return event
    }

    static func effect(
        _ input: ScConnectionRecoveryEffectV1
    ) throws -> PortableConnectionRecoveryEffect {
        switch input.type {
        case UInt32(SC_CONNECTION_EFFECT_REFRESH_DISCOVERY):
            return .refreshDiscovery(generation: input.generation)
        case UInt32(SC_CONNECTION_EFFECT_WAIT_FOR_PATH):
            return .waitForPath(afterGeneration: input.generation)
        case UInt32(SC_CONNECTION_EFFECT_DIAL):
            guard let route = route(input.value) else { throw PortableConnectionRecoveryError.malformedEffect }
            return .dial(attemptID: input.attempt_id, endpointID: input.endpoint_id, route: route)
        case UInt32(SC_CONNECTION_EFFECT_CANCEL_ATTEMPT):
            return .cancelAttempt(attemptID: input.attempt_id)
        case UInt32(SC_CONNECTION_EFFECT_ARM_TIMER):
            guard let kind = timerKind(input.value) else { throw PortableConnectionRecoveryError.malformedEffect }
            return .armTimer(token: input.timer_token, kind: kind, delayMs: input.delay_ms)
        case UInt32(SC_CONNECTION_EFFECT_CANCEL_TIMER):
            return .cancelTimer(token: input.timer_token)
        case UInt32(SC_CONNECTION_EFFECT_CLOSE_SESSION):
            return .closeSession(sessionGeneration: input.session_generation)
        case UInt32(SC_CONNECTION_EFFECT_NOTIFY_RECOVERING):
            guard let reason = PortableConnectionRecoveryReason(rawValue: input.value) else {
                throw PortableConnectionRecoveryError.malformedEffect
            }
            return .notifyRecovering(reason: reason)
        case UInt32(SC_CONNECTION_EFFECT_NOTIFY_CONNECTED):
            return .notifyConnected(sessionGeneration: input.session_generation)
        case UInt32(SC_CONNECTION_EFFECT_NOTIFY_TERMINAL):
            guard let reason = PortableConnectionTerminalReason(rawValue: input.value) else {
                throw PortableConnectionRecoveryError.malformedEffect
            }
            return .notifyTerminal(reason: reason)
        default:
            throw PortableConnectionRecoveryError.malformedEffect
        }
    }

    static func failureValue(_ value: PortableConnectionFailure) -> UInt32 {
        switch value {
        case .networkDown: return UInt32(SC_CONNECTION_FAILURE_NETWORK_DOWN)
        case .networkUnreachable: return UInt32(SC_CONNECTION_FAILURE_NETWORK_UNREACHABLE)
        case .pathLost: return UInt32(SC_CONNECTION_FAILURE_PATH_LOST)
        case .addressChanged: return UInt32(SC_CONNECTION_FAILURE_ADDRESS_CHANGED)
        case .timeout: return UInt32(SC_CONNECTION_FAILURE_TIMEOUT)
        case .authenticationRejected: return UInt32(SC_CONNECTION_FAILURE_AUTHENTICATION_REJECTED)
        case .protocolIncompatible: return UInt32(SC_CONNECTION_FAILURE_PROTOCOL_INCOMPATIBLE)
        case .userCancelled: return UInt32(SC_CONNECTION_FAILURE_USER_CANCELLED)
        }
    }

    static func route(_ value: UInt32) -> PortableConnectionRoute? {
        switch value {
        case UInt32(SC_CONNECTION_ROUTE_PREFERRED): return .preferred
        case UInt32(SC_CONNECTION_ROUTE_DEFAULT): return .defaultRoute
        default: return nil
        }
    }

    static func timerKind(_ value: UInt32) -> PortableConnectionTimerKind? {
        switch value {
        case UInt32(SC_CONNECTION_TIMER_RETRY): return .retry
        case UInt32(SC_CONNECTION_TIMER_RECOVERY_WINDOW): return .recoveryWindow
        default: return nil
        }
    }

    static func nonzero(_ value: UInt64) -> UInt64? { value == 0 ? nil : value }
}
