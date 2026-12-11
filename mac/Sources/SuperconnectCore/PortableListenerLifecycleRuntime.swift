import SuperconnectCoreFFI

/// Pull-style binding for the portable receiver-listener reducer. This object has one serialized
/// owner. It retains no listener, endpoint address, timer, callback, queue, or platform object;
/// the caller executes every returned effect and reports the matching typed completion event.
public final class PortableListenerLifecycleRuntime {
    public static var usesPortableCore: Bool {
        true
    }

    public static var hasActiveABI: Bool {
        sc_mac_rust_listener_lifecycle_active_marker() == UInt32(SC_API_VERSION_V1)
    }

    private let configuration: PortableListenerLifecycleConfiguration
    private var handle: OpaquePointer?

    public init(configuration: PortableListenerLifecycleConfiguration) throws {
        self.configuration = configuration
        guard Self.hasActiveABI else {
            throw PortableReceiverControlError.abiVersionMismatch
        }
        var input = ScListenerLifecycleConfigV1()
        input.struct_size = UInt32(MemoryLayout<ScListenerLifecycleConfigV1>.size)
        input.api_version = UInt32(SC_API_VERSION_V1)
        input.wired_enabled = configuration.wiredEnabled ? 1 : 0
        input.retry_delay_count = UInt32(configuration.retryDelaysMs.count)
        input.first_operation_id = configuration.firstOperationID
        input.reserved = 0
        withUnsafeMutableBytes(of: &input.retry_delays_ms) { bytes in
            let delays = bytes.bindMemory(to: UInt64.self)
            for (index, delay) in configuration.retryDelaysMs.enumerated() {
                delays[index] = delay
            }
        }
        var created: OpaquePointer?
        let status = sc_listener_lifecycle_new_v1(&input, &created)
        guard status == SC_OK else { throw Self.failure(status) }
        guard let created else { throw PortableReceiverControlError.coreFailure(Int32(SC_INTERNAL_ERROR)) }
        handle = created
    }

    deinit {
        if let handle {
            precondition(sc_listener_lifecycle_free_v1(handle) == SC_OK)
        }
    }

    public func apply(
        _ event: PortableListenerLifecycleEvent
    ) throws -> [PortableListenerLifecycleEffect] {
        guard let handle else { throw PortableReceiverControlError.coreUnavailable }
        var input = Self.encode(event)
        var output = Array(
            repeating: ScListenerLifecycleEffectV1(),
            count: Int(SC_LISTENER_MAX_EFFECTS)
        )
        var count: UInt32 = 0
        let status = output.withUnsafeMutableBufferPointer { buffer in
            sc_listener_lifecycle_apply_v1(
                handle,
                &input,
                buffer.baseAddress,
                UInt32(buffer.count),
                &count
            )
        }
        if status == SC_BUFFER_TOO_SMALL {
            throw PortableReceiverControlError.effectCapacityExceeded(required: Int(count))
        }
        guard status == SC_OK else { throw Self.failure(status) }
        guard count <= output.count else {
            throw PortableReceiverControlError.malformedEffect
        }
        return try output.prefix(Int(count)).map(Self.decode)
    }

    public func snapshot() throws -> PortableListenerLifecycleSnapshot {
        guard let handle else { throw PortableReceiverControlError.coreUnavailable }
        var output = ScListenerLifecycleSnapshotV1()
        output.struct_size = UInt32(MemoryLayout<ScListenerLifecycleSnapshotV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        let status = sc_listener_lifecycle_snapshot_v1(handle, &output)
        guard status == SC_OK else { throw Self.failure(status) }
        return try Self.decode(output, configuration: configuration)
    }
}

private extension PortableListenerLifecycleRuntime {
    static func encode(_ event: PortableListenerLifecycleEvent) -> ScListenerLifecycleEventV1 {
        var output = ScListenerLifecycleEventV1()
        output.struct_size = UInt32(MemoryLayout<ScListenerLifecycleEventV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        output.route = UInt32(SC_LISTENER_ROUTE_NONE)
        switch event {
        case .appStarted:
            output.type = UInt32(SC_LISTENER_EVENT_APP_STARTED)
        case .appStopped:
            output.type = UInt32(SC_LISTENER_EVENT_APP_STOPPED)
        case .wirelessEndpointAvailable(let generation):
            output.type = UInt32(SC_LISTENER_EVENT_WIRELESS_ENDPOINT_AVAILABLE)
            output.route = PortableListenerRoute.wireless.rawValue
            output.endpoint_generation = generation.rawValue
        case .wirelessEndpointChanged(let generation):
            output.type = UInt32(SC_LISTENER_EVENT_WIRELESS_ENDPOINT_CHANGED)
            output.route = PortableListenerRoute.wireless.rawValue
            output.endpoint_generation = generation.rawValue
        case .wirelessEndpointUnavailable(let generation):
            output.type = UInt32(SC_LISTENER_EVENT_WIRELESS_ENDPOINT_UNAVAILABLE)
            output.route = PortableListenerRoute.wireless.rawValue
            output.endpoint_generation = generation.rawValue
        case .bindSucceeded(let route, let attemptID):
            output.type = UInt32(SC_LISTENER_EVENT_BIND_SUCCEEDED)
            output.route = route.rawValue
            output.attempt_id = attemptID.rawValue
        case .bindFailed(let route, let attemptID):
            output.type = UInt32(SC_LISTENER_EVENT_BIND_FAILED)
            output.route = route.rawValue
            output.attempt_id = attemptID.rawValue
        case .timerFired(let route, let token):
            output.type = UInt32(SC_LISTENER_EVENT_TIMER_FIRED)
            output.route = route.rawValue
            output.timer_token = token.rawValue
        }
        return output
    }

    static func decode(
        _ input: ScListenerLifecycleEffectV1
    ) throws -> PortableListenerLifecycleEffect {
        guard input.struct_size == MemoryLayout<ScListenerLifecycleEffectV1>.size,
              input.api_version == UInt32(SC_API_VERSION_V1),
              input.reserved == 0 else {
            throw PortableReceiverControlError.malformedEffect
        }
        switch input.type {
        case UInt32(SC_LISTENER_EFFECT_START_LISTENER):
            let route = try requiredRoute(input.route)
            guard input.status == 0, input.backoff_step == 0,
                  input.timer_token == 0, input.delay_ms == 0,
                  let attempt = PortableListenerAttemptID(rawValue: input.attempt_id) else {
                throw PortableReceiverControlError.malformedEffect
            }
            let endpoint = try endpointForRoute(route, rawValue: input.endpoint_generation)
            return .startListener(route: route, endpointGeneration: endpoint, attemptID: attempt)
        case UInt32(SC_LISTENER_EFFECT_STOP_LISTENER):
            let route = try requiredRoute(input.route)
            guard input.status == 0, input.backoff_step == 0,
                  input.endpoint_generation == 0, input.timer_token == 0, input.delay_ms == 0,
                  let attempt = PortableListenerAttemptID(rawValue: input.attempt_id) else {
                throw PortableReceiverControlError.malformedEffect
            }
            return .stopListener(route: route, attemptID: attempt)
        case UInt32(SC_LISTENER_EFFECT_ARM_TIMER):
            let route = try requiredRoute(input.route)
            guard input.status == 0, input.backoff_step == 0,
                  input.endpoint_generation == 0, input.attempt_id == 0,
                  input.delay_ms > 0,
                  input.delay_ms <= PortableListenerLifecycleConfiguration.maximumRetryDelayMs,
                  let token = PortableListenerTimerToken(rawValue: input.timer_token) else {
                throw PortableReceiverControlError.malformedEffect
            }
            return .armTimer(route: route, token: token, delayMs: input.delay_ms)
        case UInt32(SC_LISTENER_EFFECT_CANCEL_TIMER):
            let route = try requiredRoute(input.route)
            guard input.status == 0, input.backoff_step == 0,
                  input.endpoint_generation == 0, input.attempt_id == 0, input.delay_ms == 0,
                  let token = PortableListenerTimerToken(rawValue: input.timer_token) else {
                throw PortableReceiverControlError.malformedEffect
            }
            return .cancelTimer(route: route, token: token)
        case UInt32(SC_LISTENER_EFFECT_STATUS):
            return .status(try decodeStatus(input))
        default:
            throw PortableReceiverControlError.malformedEffect
        }
    }

    static func decodeStatus(
        _ input: ScListenerLifecycleEffectV1
    ) throws -> PortableListenerStatusUpdate {
        guard let status = PortableListenerStatus(rawValue: input.status) else {
            throw PortableReceiverControlError.malformedEffect
        }
        let route = try optionalRoute(input.route)
        let endpoint = try optionalEndpoint(input.endpoint_generation)
        let attempt = try optionalAttempt(input.attempt_id)
        let token = try optionalToken(input.timer_token)
        let update = PortableListenerStatusUpdate(
            route: route,
            status: status,
            endpointGeneration: endpoint,
            attemptID: attempt,
            retryToken: token,
            delayMs: input.delay_ms,
            backoffStep: input.backoff_step
        )
        guard statusShapeIsValid(update) else {
            throw PortableReceiverControlError.malformedEffect
        }
        return update
    }

    static func statusShapeIsValid(_ value: PortableListenerStatusUpdate) -> Bool {
        let noWork = value.endpointGeneration == nil && value.attemptID == nil
            && value.retryToken == nil && value.delayMs == 0 && value.backoffStep == 0
        switch value.status {
        case .appStarted, .appStopped:
            return value.route == nil && noWork
        case .binding, .listening:
            return value.route != nil && value.attemptID != nil && value.retryToken == nil
                && value.delayMs == 0 && value.backoffStep <= 8
                && endpointMatchesRoute(value.endpointGeneration, value.route)
        case .retryScheduled:
            return value.route != nil && value.attemptID == nil && value.retryToken != nil
                && value.delayMs > 0 && value.delayMs <= 60_000 && value.backoffStep > 0
                && value.backoffStep <= 8
                && endpointMatchesRoute(value.endpointGeneration, value.route)
        case .endpointUnavailable:
            return value.route == .wireless && noWork
        case .routeStopped:
            return value.route != nil && noWork
        case .identifierSpaceExhausted:
            return value.route != nil && value.attemptID == nil && value.retryToken == nil
                && value.delayMs == 0 && value.backoffStep <= 8
                && endpointMatchesRoute(value.endpointGeneration, value.route)
        }
    }

    static func decode(
        _ input: ScListenerLifecycleSnapshotV1,
        configuration: PortableListenerLifecycleConfiguration
    ) throws -> PortableListenerLifecycleSnapshot {
        guard input.struct_size == MemoryLayout<ScListenerLifecycleSnapshotV1>.size,
              input.api_version == UInt32(SC_API_VERSION_V1), input.reserved == 0,
              input.running <= 1, input.wired_enabled <= 1,
              (input.wired_enabled != 0) == configuration.wiredEnabled else {
            throw PortableReceiverControlError.malformedSnapshot
        }
        let observation = try optionalEndpoint(input.wireless_observation_generation)
        let endpoint = try optionalEndpoint(input.wireless_endpoint_generation)
        guard endpoint == nil || endpoint == observation else {
            throw PortableReceiverControlError.malformedSnapshot
        }
        let wired = try routeSnapshot(
            route: .wired,
            phase: input.wired_phase,
            endpoint: nil,
            attempt: input.wired_attempt_id,
            token: input.wired_retry_token,
            step: input.wired_backoff_step,
            maxStep: configuration.retryDelaysMs.count
        )
        let wireless = try routeSnapshot(
            route: .wireless,
            phase: input.wireless_phase,
            endpoint: endpoint,
            attempt: input.wireless_attempt_id,
            token: input.wireless_retry_token,
            step: input.wireless_backoff_step,
            maxStep: configuration.retryDelaysMs.count
        )
        let running = input.running != 0
        guard running || wired.phase == .stopped && wireless.phase == .stopped,
              wired.phase == .stopped || running && configuration.wiredEnabled,
              wireless.phase == .stopped || running && endpoint != nil else {
            throw PortableReceiverControlError.malformedSnapshot
        }
        return PortableListenerLifecycleSnapshot(
            running: running,
            wiredEnabled: configuration.wiredEnabled,
            wirelessObservationGeneration: observation,
            wirelessEndpointGeneration: endpoint,
            wired: wired,
            wireless: wireless,
            nextOperationID: input.next_operation_id
        )
    }

    static func routeSnapshot(
        route: PortableListenerRoute,
        phase rawPhase: UInt32,
        endpoint: PortableListenerEndpointGeneration?,
        attempt rawAttempt: UInt64,
        token rawToken: UInt64,
        step: UInt32,
        maxStep: Int
    ) throws -> PortableListenerRouteSnapshot {
        guard let phase = PortableListenerPhase(rawValue: rawPhase), step <= maxStep else {
            throw PortableReceiverControlError.malformedSnapshot
        }
        let attempt = try optionalAttempt(rawAttempt)
        let token = try optionalToken(rawToken)
        let shapeIsValid: Bool
        switch phase {
        case .stopped:
            shapeIsValid = attempt == nil && token == nil
        case .binding, .listening:
            shapeIsValid = attempt != nil && token == nil
        case .waitingRetry:
            shapeIsValid = attempt == nil && token != nil && step > 0
        }
        guard shapeIsValid, route == .wired || phase == .stopped || endpoint != nil else {
            throw PortableReceiverControlError.malformedSnapshot
        }
        return PortableListenerRouteSnapshot(
            phase: phase,
            endpointGeneration: endpoint,
            attemptID: attempt,
            retryToken: token,
            backoffStep: step
        )
    }

    static func endpointMatchesRoute(
        _ endpoint: PortableListenerEndpointGeneration?,
        _ route: PortableListenerRoute?
    ) -> Bool {
        route == .wireless ? endpoint != nil : endpoint == nil
    }

    static func endpointForRoute(
        _ route: PortableListenerRoute,
        rawValue: UInt64
    ) throws -> PortableListenerEndpointGeneration? {
        let endpoint = try optionalEndpoint(rawValue)
        guard endpointMatchesRoute(endpoint, route) else {
            throw PortableReceiverControlError.malformedEffect
        }
        return endpoint
    }

    static func requiredRoute(_ rawValue: UInt32) throws -> PortableListenerRoute {
        guard let value = PortableListenerRoute(rawValue: rawValue) else {
            throw PortableReceiverControlError.malformedEffect
        }
        return value
    }

    static func optionalRoute(_ rawValue: UInt32) throws -> PortableListenerRoute? {
        if rawValue == UInt32(SC_LISTENER_ROUTE_NONE) { return nil }
        return try requiredRoute(rawValue)
    }

    static func optionalEndpoint(
        _ rawValue: UInt64
    ) throws -> PortableListenerEndpointGeneration? {
        if rawValue == 0 { return nil }
        guard let value = PortableListenerEndpointGeneration(rawValue: rawValue) else {
            throw PortableReceiverControlError.malformedEffect
        }
        return value
    }

    static func optionalAttempt(_ rawValue: UInt64) throws -> PortableListenerAttemptID? {
        if rawValue == 0 { return nil }
        guard let value = PortableListenerAttemptID(rawValue: rawValue) else {
            throw PortableReceiverControlError.malformedEffect
        }
        return value
    }

    static func optionalToken(_ rawValue: UInt64) throws -> PortableListenerTimerToken? {
        if rawValue == 0 { return nil }
        guard let value = PortableListenerTimerToken(rawValue: rawValue) else {
            throw PortableReceiverControlError.malformedEffect
        }
        return value
    }

    static func failure(_ status: ScStatus) -> PortableReceiverControlError {
        .coreFailure(Int32(status))
    }
}
