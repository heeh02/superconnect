import SuperconnectCore
import SuperconnectCoreFFI

enum MacPrivateReceiverPresentationCodec {
    static func config(inputReturnSupported: Bool) -> ScReceiverPresentationConfigV1 {
        var value = ScReceiverPresentationConfigV1()
        value.struct_size = UInt32(MemoryLayout<ScReceiverPresentationConfigV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        value.input_return_supported = inputReturnSupported ? 1 : 0
        value.initial_control = UInt32(SC_RECEIVER_PRESENTATION_CONTROL_UNAVAILABLE)
        return value
    }

    static func event(_ fact: MacPrivateReceiverPresentationFact) -> ScReceiverPresentationEventV1 {
        var value = ScReceiverPresentationEventV1()
        value.struct_size = UInt32(MemoryLayout<ScReceiverPresentationEventV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        switch fact {
        case .listenerStarting:
            value.type = UInt32(SC_RECEIVER_PRESENTATION_EVENT_LISTENER_STARTING)
        case .listenerListening:
            value.type = UInt32(SC_RECEIVER_PRESENTATION_EVENT_LISTENER_LISTENING)
        case .listenerRebinding(let anotherRouteReady):
            value.type = UInt32(SC_RECEIVER_PRESENTATION_EVENT_LISTENER_REBINDING)
            value.reason = MacPrivateReceiverPresentationReason.wirelessEndpointChanged.rawValue
            value.flags = anotherRouteReady ? UInt32(SC_RECEIVER_PRESENTATION_EVENT_FLAG_PRIMARY) : 0
        case .listenerRetryScheduled(let delayMs, let anotherRouteReady):
            value.type = UInt32(SC_RECEIVER_PRESENTATION_EVENT_LISTENER_RETRY_SCHEDULED)
            value.first = delayMs
            value.flags = anotherRouteReady ? UInt32(SC_RECEIVER_PRESENTATION_EVENT_FLAG_PRIMARY) : 0
        case .listenerFailed:
            value.type = UInt32(SC_RECEIVER_PRESENTATION_EVENT_LISTENER_FAILED)
        case .admissionAccepted(let generation):
            fillSession(&value, type: SC_RECEIVER_PRESENTATION_EVENT_ADMISSION_ACCEPTED, generation: generation)
        case .admissionAwaitingApproval(let generation):
            fillSession(&value, type: SC_RECEIVER_PRESENTATION_EVENT_ADMISSION_AWAITING_APPROVAL, generation: generation)
        case .admissionAuthenticated(let generation):
            fillSession(&value, type: SC_RECEIVER_PRESENTATION_EVENT_ADMISSION_AUTHENTICATED, generation: generation)
        case .admissionRejected(let generation):
            fillSession(&value, type: SC_RECEIVER_PRESENTATION_EVENT_ADMISSION_REJECTED, generation: generation)
        case .capabilityCommitted(let generation, let projection):
            fillSession(&value, type: SC_RECEIVER_PRESENTATION_EVENT_CAPABILITY_COMMITTED, generation: generation)
            value.first = UInt32(projection.rawValue)
        case .sessionReady(let generation):
            fillSession(&value, type: SC_RECEIVER_PRESENTATION_EVENT_SESSION_READY, generation: generation)
        case .sessionClosed(let generation):
            fillSession(&value, type: SC_RECEIVER_PRESENTATION_EVENT_SESSION_CLOSED, generation: generation)
        case .sessionFailed(let generation):
            fillSession(&value, type: SC_RECEIVER_PRESENTATION_EVENT_SESSION_FAILED, generation: generation)
        case .mediaConfigured(let generation, let width, let height):
            fillSession(&value, type: SC_RECEIVER_PRESENTATION_EVENT_MEDIA_CONFIGURED, generation: generation)
            value.first = width
            value.second = height
        case .mediaAwaitingAnchor(let generation, let reason):
            fillReason(&value, type: SC_RECEIVER_PRESENTATION_EVENT_MEDIA_AWAITING_ANCHOR, generation: generation, reason: reason)
        case .mediaAnchorDecoded(let generation):
            fillSession(&value, type: SC_RECEIVER_PRESENTATION_EVENT_MEDIA_ANCHOR_DECODED, generation: generation)
        case .mediaRecoveryStarted(let generation, let reason):
            fillReason(&value, type: SC_RECEIVER_PRESENTATION_EVENT_MEDIA_RECOVERY_STARTED, generation: generation, reason: reason)
        case .mediaHealthy(let generation, let zeroCopy):
            fillSession(&value, type: SC_RECEIVER_PRESENTATION_EVENT_MEDIA_HEALTHY, generation: generation)
            value.flags = zeroCopy ? UInt32(SC_RECEIVER_PRESENTATION_EVENT_FLAG_PRIMARY) : 0
        case .mediaDegraded(let generation, let reason):
            fillReason(&value, type: SC_RECEIVER_PRESENTATION_EVENT_MEDIA_DEGRADED, generation: generation, reason: reason)
        case .mediaFailed(let generation, let reason):
            fillReason(&value, type: SC_RECEIVER_PRESENTATION_EVENT_MEDIA_FAILED, generation: generation, reason: reason)
        case .mediaProgress(let generation, let revision, let phase, let bottleneck, let fatal):
            fillSession(&value, type: SC_RECEIVER_PRESENTATION_EVENT_MEDIA_PROGRESS, generation: generation)
            value.revision = revision
            value.first = phase.rawValue
            value.second = bottleneck.rawValue
            value.third = fatal?.rawValue ?? 0
        case .inputLocal(let generation):
            fillSession(&value, type: SC_RECEIVER_PRESENTATION_EVENT_INPUT_LOCAL, generation: generation)
        case .inputArming(let generation):
            fillSession(&value, type: SC_RECEIVER_PRESENTATION_EVENT_INPUT_ARMING, generation: generation)
        case .inputRemote(let generation):
            fillSession(&value, type: SC_RECEIVER_PRESENTATION_EVENT_INPUT_REMOTE, generation: generation)
        case .inputReleasing(let generation):
            fillSession(&value, type: SC_RECEIVER_PRESENTATION_EVENT_INPUT_RELEASING, generation: generation)
        case .inputUnavailable(let generation):
            fillSession(&value, type: SC_RECEIVER_PRESENTATION_EVENT_INPUT_UNAVAILABLE, generation: generation)
        case .inputFailed(let generation):
            fillSession(&value, type: SC_RECEIVER_PRESENTATION_EVENT_INPUT_FAILED, generation: generation)
        }
        return value
    }

    static func snapshotSlot() -> ScReceiverPresentationSnapshotV1 {
        var value = ScReceiverPresentationSnapshotV1()
        value.struct_size = UInt32(MemoryLayout<ScReceiverPresentationSnapshotV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        return value
    }

    static func updateSlot() -> ScReceiverPresentationUpdateV1 {
        var value = ScReceiverPresentationUpdateV1()
        value.struct_size = UInt32(MemoryLayout<ScReceiverPresentationUpdateV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        return value
    }

    static func snapshot(
        _ value: ScReceiverPresentationSnapshotV1
    ) throws -> MacPrivateReceiverPresentationSnapshot {
        let expectedSize = UInt32(MemoryLayout<ScReceiverPresentationSnapshotV1>.size)
        let knownFlags = UInt32(SC_RECEIVER_PRESENTATION_FLAG_LISTENER_READY)
            | UInt32(SC_RECEIVER_PRESENTATION_FLAG_ANCHOR_DECODED)
            | UInt32(SC_RECEIVER_PRESENTATION_FLAG_ANCHOR_PRESENTED)
            | UInt32(SC_RECEIVER_PRESENTATION_FLAG_SHOWS_VIDEO)
            | UInt32(SC_RECEIVER_PRESENTATION_FLAG_OUTPUT_PATH_KNOWN)
            | UInt32(SC_RECEIVER_PRESENTATION_FLAG_SOFTWARE_VIDEO_PATH)
            | UInt32(SC_RECEIVER_PRESENTATION_FLAG_INPUT_RETURN_SUPPORTED)
        guard value.struct_size == expectedSize,
              value.api_version == UInt32(SC_API_VERSION_V1),
              value.reserved == 0,
              value.reserved_u64.0 == 0,
              value.reserved_u64.1 == 0,
              value.reserved_u64.2 == 0,
              value.flags & ~knownFlags == 0,
              let phase = MacPrivateReceiverPresentationPhase(rawValue: value.phase),
              let control = MacPrivateReceiverPresentationControl(rawValue: value.control),
              let tone = MacPrivateReceiverPresentationTone(rawValue: value.tone),
              let reason = MacPrivateReceiverPresentationReason(rawValue: value.reason),
              let action = MacPrivateReceiverPresentationAction(rawValue: value.action),
              let noticeReason = MacPrivateReceiverPresentationReason(rawValue: value.notice_reason),
              let noticeAction = MacPrivateReceiverPresentationAction(rawValue: value.notice_action),
              value.projection <= UInt32(UInt8.max),
              let projection = PortableCapabilityProjection(rawValue: UInt8(value.projection)),
              let mediaPhase = PortableReceiverProgressPhase(rawValue: value.media_progress_phase),
              let bottleneck = PortableReceiverProgressBottleneckStage(rawValue: value.media_bottleneck)
        else { throw MacPrivateReceiverPresentationError.malformedResult }
        let fatal = try optionalFatal(value.media_fatal_reason)
        let listenerReady = flag(value.flags, SC_RECEIVER_PRESENTATION_FLAG_LISTENER_READY)
        let anchorDecoded = flag(value.flags, SC_RECEIVER_PRESENTATION_FLAG_ANCHOR_DECODED)
        let anchorPresented = flag(value.flags, SC_RECEIVER_PRESENTATION_FLAG_ANCHOR_PRESENTED)
        let showsVideo = flag(value.flags, SC_RECEIVER_PRESENTATION_FLAG_SHOWS_VIDEO)
        let outputPathKnown = flag(value.flags, SC_RECEIVER_PRESENTATION_FLAG_OUTPUT_PATH_KNOWN)
        let softwareVideoPath = flag(value.flags, SC_RECEIVER_PRESENTATION_FLAG_SOFTWARE_VIDEO_PATH)
        let inputSupported = flag(value.flags, SC_RECEIVER_PRESENTATION_FLAG_INPUT_RETURN_SUPPORTED)
        guard (mediaPhase == .fatal) == (fatal != nil),
              !anchorPresented || anchorDecoded,
              showsVideo == (value.generation > 0 && anchorDecoded && phase != .failed),
              !softwareVideoPath || outputPathKnown,
              inputSupported || control == .unavailable,
              value.generation != 0 || (!anchorDecoded && !anchorPresented && !showsVideo)
        else { throw MacPrivateReceiverPresentationError.malformedResult }
        return .init(
            phase: phase,
            control: control,
            tone: tone,
            reason: reason,
            action: action,
            noticeReason: noticeReason,
            noticeAction: noticeAction,
            projection: projection,
            mediaProgressPhase: mediaPhase,
            mediaBottleneck: bottleneck,
            mediaFatalReason: fatal,
            generation: value.generation,
            progressRevision: value.progress_revision,
            videoWidth: value.video_width,
            videoHeight: value.video_height,
            retryDelayMs: value.retry_delay_ms,
            listenerReady: listenerReady,
            anchorDecoded: anchorDecoded,
            anchorPresented: anchorPresented,
            showsVideo: showsVideo,
            outputPathKnown: outputPathKnown,
            softwareVideoPath: softwareVideoPath,
            inputReturnSupported: inputSupported
        )
    }

    static func update(
        _ value: ScReceiverPresentationUpdateV1
    ) throws -> MacPrivateReceiverPresentationUpdate {
        guard value.struct_size == UInt32(MemoryLayout<ScReceiverPresentationUpdateV1>.size),
              value.api_version == UInt32(SC_API_VERSION_V1),
              value.accepted <= 1,
              value.changed <= 1,
              value.reserved == 0,
              let rejection = rejection(value.rejection),
              (value.accepted == 1) == (rejection == .none),
              value.changed == 0 || value.accepted == 1
        else { throw MacPrivateReceiverPresentationError.malformedResult }
        return .init(
            accepted: value.accepted == 1,
            changed: value.changed == 1,
            rejection: rejection,
            snapshot: try snapshot(value.snapshot)
        )
    }
}

private extension MacPrivateReceiverPresentationCodec {
    static func fillSession(
        _ value: inout ScReceiverPresentationEventV1,
        type: Int,
        generation: UInt64
    ) {
        value.type = UInt32(type)
        value.generation = generation
    }

    static func fillReason(
        _ value: inout ScReceiverPresentationEventV1,
        type: Int,
        generation: UInt64,
        reason: MacPrivateReceiverPresentationReason
    ) {
        fillSession(&value, type: type, generation: generation)
        value.reason = reason.rawValue
    }

    static func flag(_ flags: UInt32, _ value: Int) -> Bool {
        flags & UInt32(value) != 0
    }

    static func optionalFatal(
        _ value: UInt32
    ) throws -> PortableReceiverProgressFatalReason? {
        if value == 0 { return nil }
        guard let result = PortableReceiverProgressFatalReason(rawValue: value) else {
            throw MacPrivateReceiverPresentationError.malformedResult
        }
        return result
    }

    static func rejection(_ value: UInt32) -> MacPrivateReceiverPresentationRejection? {
        switch value {
        case UInt32(SC_RECEIVER_PRESENTATION_REJECT_NONE):
            MacPrivateReceiverPresentationRejection.none
        case UInt32(SC_RECEIVER_PRESENTATION_REJECT_INVALID_GENERATION): .invalidGeneration
        case UInt32(SC_RECEIVER_PRESENTATION_REJECT_STALE_GENERATION): .staleGeneration
        case UInt32(SC_RECEIVER_PRESENTATION_REJECT_ACTIVE_OWNER): .activeOwner
        case UInt32(SC_RECEIVER_PRESENTATION_REJECT_UNSUPPORTED_INPUT): .unsupportedInput
        case UInt32(SC_RECEIVER_PRESENTATION_REJECT_INVALID_MEDIA_FACT): .invalidMediaFact
        case UInt32(SC_RECEIVER_PRESENTATION_REJECT_STALE_PROGRESS_REVISION): .staleProgressRevision
        default: nil
        }
    }
}
