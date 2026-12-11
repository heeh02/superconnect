import Foundation

enum IPadCanonicalListenerRoute: UInt32, Equatable {
    case wired = 1
    case wireless = 2
}

enum IPadCanonicalListenerStatus: Equatable {
    case appStarted
    case appStopped
    case binding(route: IPadCanonicalListenerRoute, attemptID: UInt64)
    case listening(route: IPadCanonicalListenerRoute, attemptID: UInt64)
    case retryScheduled(route: IPadCanonicalListenerRoute, token: UInt64,
                        delayMs: UInt64, step: UInt32)
    case endpointUnavailable
    case routeStopped(IPadCanonicalListenerRoute)
    case identifierSpaceExhausted(IPadCanonicalListenerRoute)
}

enum IPadCanonicalListenerEvent {
    case appStarted
    case appStopped
    case bindSucceeded(route: IPadCanonicalListenerRoute, attemptID: UInt64)
    case bindFailed(route: IPadCanonicalListenerRoute, attemptID: UInt64)
    case timerFired(route: IPadCanonicalListenerRoute, token: UInt64)
}

enum IPadCanonicalListenerEffect: Equatable {
    case start(route: IPadCanonicalListenerRoute, attemptID: UInt64)
    case stop(route: IPadCanonicalListenerRoute, attemptID: UInt64)
    case armTimer(route: IPadCanonicalListenerRoute, token: UInt64, delayMs: UInt64)
    case cancelTimer(route: IPadCanonicalListenerRoute, token: UInt64)
    case status(IPadCanonicalListenerStatus)
}

/// Single-owner projection over the canonical Rust listener reducer. It owns no socket or timer.
final class IPadCanonicalListenerLifecycle {
    private var handle: OpaquePointer?

    init(retryDelaysMs: [UInt64] = [250, 500, 1_000, 2_000, 5_000]) throws {
        try IPadCoreABI.validate()
        guard !retryDelaysMs.isEmpty,
              retryDelaysMs.count <= Int(SC_LISTENER_MAX_BACKOFF_STEPS) else {
            throw IPadCoreError.malformedFrame
        }
        var config = ScListenerLifecycleConfigV1()
        config.struct_size = UInt32(MemoryLayout<ScListenerLifecycleConfigV1>.size)
        config.api_version = UInt32(SC_API_VERSION_V1)
        config.wired_enabled = 1
        config.retry_delay_count = UInt32(retryDelaysMs.count)
        config.first_operation_id = 1
        withUnsafeMutableBytes(of: &config.retry_delays_ms) { bytes in
            let delays = bytes.bindMemory(to: UInt64.self)
            for (index, value) in retryDelaysMs.enumerated() { delays[index] = value }
        }
        let status = sc_listener_lifecycle_new_v1(&config, &handle)
        guard status == SC_OK, handle != nil else { throw IPadCoreError.coreFailure(status) }
    }

    deinit {
        if let handle { precondition(sc_listener_lifecycle_free_v1(handle) == SC_OK) }
    }

    func apply(_ event: IPadCanonicalListenerEvent) throws -> [IPadCanonicalListenerEffect] {
        guard let handle else { throw IPadCoreError.incompatibleABI }
        var input = Self.encode(event)
        var output = Array(repeating: ScListenerLifecycleEffectV1(),
                           count: Int(SC_LISTENER_MAX_EFFECTS))
        var count: UInt32 = 0
        let status = output.withUnsafeMutableBufferPointer { buffer in
            sc_listener_lifecycle_apply_v1(
                handle, &input, buffer.baseAddress, UInt32(buffer.count), &count)
        }
        guard status == SC_OK, count <= output.count else {
            throw IPadCoreError.coreFailure(status == SC_OK ? Int32(SC_INTERNAL_ERROR) : status)
        }
        return try output.prefix(Int(count)).map(Self.decode)
    }
}

private extension IPadCanonicalListenerLifecycle {
    static func encode(_ event: IPadCanonicalListenerEvent) -> ScListenerLifecycleEventV1 {
        var value = ScListenerLifecycleEventV1()
        value.struct_size = UInt32(MemoryLayout<ScListenerLifecycleEventV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        switch event {
        case .appStarted:
            value.type = UInt32(SC_LISTENER_EVENT_APP_STARTED)
        case .appStopped:
            value.type = UInt32(SC_LISTENER_EVENT_APP_STOPPED)
        case .bindSucceeded(let route, let attemptID):
            value.type = UInt32(SC_LISTENER_EVENT_BIND_SUCCEEDED)
            value.route = route.rawValue
            value.attempt_id = attemptID
        case .bindFailed(let route, let attemptID):
            value.type = UInt32(SC_LISTENER_EVENT_BIND_FAILED)
            value.route = route.rawValue
            value.attempt_id = attemptID
        case .timerFired(let route, let token):
            value.type = UInt32(SC_LISTENER_EVENT_TIMER_FIRED)
            value.route = route.rawValue
            value.timer_token = token
        }
        return value
    }

    static func decode(_ value: ScListenerLifecycleEffectV1) throws
        -> IPadCanonicalListenerEffect {
        guard value.struct_size == MemoryLayout<ScListenerLifecycleEffectV1>.size,
              value.api_version == UInt32(SC_API_VERSION_V1), value.reserved == 0 else {
            throw IPadCoreError.malformedFrame
        }
        switch value.type {
        case UInt32(SC_LISTENER_EFFECT_START_LISTENER):
            let selected = try route(value.route)
            guard value.status == 0, value.backoff_step == 0, value.timer_token == 0,
                  value.delay_ms == 0, endpointMatches(value.endpoint_generation, selected) else {
                throw IPadCoreError.malformedFrame
            }
            return .start(route: selected, attemptID: try required(value.attempt_id))
        case UInt32(SC_LISTENER_EFFECT_STOP_LISTENER):
            guard value.status == 0, value.backoff_step == 0, value.endpoint_generation == 0,
                  value.timer_token == 0, value.delay_ms == 0 else {
                throw IPadCoreError.malformedFrame
            }
            return .stop(route: try route(value.route), attemptID: try required(value.attempt_id))
        case UInt32(SC_LISTENER_EFFECT_ARM_TIMER):
            guard value.status == 0, value.backoff_step == 0, value.endpoint_generation == 0,
                  value.attempt_id == 0, value.delay_ms <= 60_000 else {
                throw IPadCoreError.malformedFrame
            }
            return .armTimer(route: try route(value.route), token: try required(value.timer_token),
                             delayMs: try required(value.delay_ms))
        case UInt32(SC_LISTENER_EFFECT_CANCEL_TIMER):
            guard value.status == 0, value.backoff_step == 0, value.endpoint_generation == 0,
                  value.attempt_id == 0, value.delay_ms == 0 else {
                throw IPadCoreError.malformedFrame
            }
            return .cancelTimer(route: try route(value.route),
                                token: try required(value.timer_token))
        case UInt32(SC_LISTENER_EFFECT_STATUS):
            return .status(try status(value))
        default:
            throw IPadCoreError.malformedFrame
        }
    }

    static func status(_ value: ScListenerLifecycleEffectV1) throws
        -> IPadCanonicalListenerStatus {
        switch value.status {
        case UInt32(SC_LISTENER_STATUS_APP_STARTED):
            guard value.route == 0, zeroWork(value) else { throw IPadCoreError.malformedFrame }
            return .appStarted
        case UInt32(SC_LISTENER_STATUS_APP_STOPPED):
            guard value.route == 0, zeroWork(value) else { throw IPadCoreError.malformedFrame }
            return .appStopped
        case UInt32(SC_LISTENER_STATUS_BINDING):
            let selected = try route(value.route)
            guard value.timer_token == 0, value.delay_ms == 0, value.backoff_step <= 8,
                  endpointMatches(value.endpoint_generation, selected) else {
                throw IPadCoreError.malformedFrame
            }
            return .binding(route: selected, attemptID: try required(value.attempt_id))
        case UInt32(SC_LISTENER_STATUS_LISTENING):
            let selected = try route(value.route)
            guard value.timer_token == 0, value.delay_ms == 0, value.backoff_step <= 8,
                  endpointMatches(value.endpoint_generation, selected) else {
                throw IPadCoreError.malformedFrame
            }
            return .listening(route: selected, attemptID: try required(value.attempt_id))
        case UInt32(SC_LISTENER_STATUS_RETRY_SCHEDULED):
            let selected = try route(value.route)
            guard value.attempt_id == 0, value.backoff_step > 0, value.backoff_step <= 8,
                  value.delay_ms <= 60_000,
                  endpointMatches(value.endpoint_generation, selected) else {
                throw IPadCoreError.malformedFrame
            }
            return .retryScheduled(route: selected,
                token: try required(value.timer_token), delayMs: try required(value.delay_ms),
                step: value.backoff_step)
        case UInt32(SC_LISTENER_STATUS_ENDPOINT_UNAVAILABLE):
            guard value.route == IPadCanonicalListenerRoute.wireless.rawValue,
                  zeroWork(value) else { throw IPadCoreError.malformedFrame }
            return .endpointUnavailable
        case UInt32(SC_LISTENER_STATUS_ROUTE_STOPPED):
            guard zeroWork(value) else { throw IPadCoreError.malformedFrame }
            return .routeStopped(try route(value.route))
        case UInt32(SC_LISTENER_STATUS_IDENTIFIER_SPACE_EXHAUSTED):
            let selected = try route(value.route)
            guard value.attempt_id == 0, value.timer_token == 0, value.delay_ms == 0,
                  value.backoff_step <= 8,
                  endpointMatches(value.endpoint_generation, selected) else {
                throw IPadCoreError.malformedFrame
            }
            return .identifierSpaceExhausted(selected)
        default: throw IPadCoreError.malformedFrame
        }
    }

    static func route(_ raw: UInt32) throws -> IPadCanonicalListenerRoute {
        guard let route = IPadCanonicalListenerRoute(rawValue: raw) else {
            throw IPadCoreError.malformedFrame
        }
        return route
    }

    static func required(_ value: UInt64) throws -> UInt64 {
        guard value != 0 else { throw IPadCoreError.malformedFrame }
        return value
    }

    static func endpointMatches(_ value: UInt64, _ route: IPadCanonicalListenerRoute) -> Bool {
        route == .wired ? value == 0 : value != 0
    }

    static func zeroWork(_ value: ScListenerLifecycleEffectV1) -> Bool {
        value.backoff_step == 0 && value.endpoint_generation == 0 && value.attempt_id == 0
            && value.timer_token == 0 && value.delay_ms == 0
    }
}
