import SuperconnectCoreFFI

enum PortableReceiverProgressCodec {
    static func config(
        maxTrackedFrames: UInt32,
        generation: UInt64,
        startedAtUS: UInt64
    ) -> ScReceiverProgressConfigV1 {
        var value = ScReceiverProgressConfigV1()
        value.struct_size = UInt32(MemoryLayout<ScReceiverProgressConfigV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        value.max_tracked_frames = maxTrackedFrames
        value.session_generation = generation
        value.started_at_us = startedAtUS
        return value
    }

    static func event(_ input: PortableReceiverProgressEvent) -> ScReceiverProgressEventV1 {
        var value = ScReceiverProgressEventV1()
        value.struct_size = UInt32(MemoryLayout<ScReceiverProgressEventV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        switch input {
        case .receiverComplete(let generation, let frame, let timestamp, let anchor):
            fillStage(
                &value,
                type: UInt32(SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE),
                generation: generation,
                frame: frame,
                timestamp: timestamp
            )
            value.anchor = anchor ? 1 : 0
        case .decoderSubmit(let generation, let frame, let timestamp):
            fillStage(
                &value,
                type: UInt32(SC_RECEIVER_PROGRESS_EVENT_DECODER_SUBMIT),
                generation: generation,
                frame: frame,
                timestamp: timestamp
            )
        case .decoderOutput(let generation, let frame, let timestamp):
            fillStage(
                &value,
                type: UInt32(SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT),
                generation: generation,
                frame: frame,
                timestamp: timestamp
            )
        case .renderCalled(let generation, let frame, let timestamp):
            fillStage(
                &value,
                type: UInt32(SC_RECEIVER_PROGRESS_EVENT_RENDER_CALLED),
                generation: generation,
                frame: frame,
                timestamp: timestamp
            )
        case .presented(let generation, let frame, let timestamp):
            fillStage(
                &value,
                type: UInt32(SC_RECEIVER_PROGRESS_EVENT_PRESENTED),
                generation: generation,
                frame: frame,
                timestamp: timestamp
            )
        case .observationEnded(let generation, let frame, let timestamp):
            fillStage(
                &value,
                type: UInt32(SC_RECEIVER_PROGRESS_EVENT_OBSERVATION_ENDED),
                generation: generation,
                frame: frame,
                timestamp: timestamp
            )
        case .awaitingAnchor(let generation, let timestamp):
            fillLifecycle(
                &value,
                type: UInt32(SC_RECEIVER_PROGRESS_EVENT_AWAITING_ANCHOR),
                generation: generation,
                timestamp: timestamp
            )
        case .recoveryStarted(let generation, let timestamp):
            fillLifecycle(
                &value,
                type: UInt32(SC_RECEIVER_PROGRESS_EVENT_RECOVERY_STARTED),
                generation: generation,
                timestamp: timestamp
            )
        case .fatal(let generation, let timestamp, let reason):
            fillLifecycle(
                &value,
                type: UInt32(SC_RECEIVER_PROGRESS_EVENT_FATAL),
                generation: generation,
                timestamp: timestamp
            )
            value.fatal_reason = reason.rawValue
        case .reset(let generation, let timestamp):
            fillLifecycle(
                &value,
                type: UInt32(SC_RECEIVER_PROGRESS_EVENT_RESET),
                generation: generation,
                timestamp: timestamp
            )
        }
        return value
    }

    static func effectSlot() -> ScReceiverProgressEffectV1 {
        var value = ScReceiverProgressEffectV1()
        value.struct_size = UInt32(MemoryLayout<ScReceiverProgressEffectV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        return value
    }

    static func snapshotSlot() -> ScReceiverProgressSnapshotV1 {
        var value = ScReceiverProgressSnapshotV1()
        value.struct_size = UInt32(MemoryLayout<ScReceiverProgressSnapshotV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        return value
    }

    static func effect(_ value: ScReceiverProgressEffectV1) throws
        -> PortableReceiverProgressEffect {
        switch value.type {
        case UInt32(SC_RECEIVER_PROGRESS_EFFECT_STAGE_RECORDED):
            guard let stage = PortableReceiverProgressStage(rawValue: value.stage),
                  value.flags & ~knownEffectFlags == 0 else {
                throw PortableReceiverProgressError.malformedResult
            }
            return .stageRecorded(
                generation: value.session_generation,
                stage: stage,
                sourceFrameID: value.source_frame_id,
                tracked: value.flags & UInt32(SC_RECEIVER_PROGRESS_EFFECT_FLAG_TRACKED) != 0,
                anchorActivated: value.flags
                    & UInt32(SC_RECEIVER_PROGRESS_EFFECT_FLAG_ANCHOR_ACTIVATED) != 0
            )
        case UInt32(SC_RECEIVER_PROGRESS_EFFECT_PHASE_CHANGED):
            guard let previous = PortableReceiverProgressPhase(rawValue: value.previous_phase),
                  let current = PortableReceiverProgressPhase(rawValue: value.phase) else {
                throw PortableReceiverProgressError.malformedResult
            }
            return .phaseChanged(
                generation: value.session_generation,
                previous: previous,
                current: current,
                flushedFrames: value.flushed_frames
            )
        case UInt32(SC_RECEIVER_PROGRESS_EFFECT_FATAL_LATCHED):
            guard value.phase == PortableReceiverProgressPhase.fatal.rawValue,
                  let previous = PortableReceiverProgressPhase(rawValue: value.previous_phase),
                  let reason = PortableReceiverProgressFatalReason(rawValue: value.fatal_reason)
            else { throw PortableReceiverProgressError.malformedResult }
            return .fatalLatched(
                generation: value.session_generation,
                previous: previous,
                reason: reason,
                flushedFrames: value.flushed_frames
            )
        case UInt32(SC_RECEIVER_PROGRESS_EFFECT_OBSERVATION_ENDED):
            guard value.stage == PortableReceiverProgressStage.renderCalled.rawValue,
                  value.source_frame_id != 0 else {
                throw PortableReceiverProgressError.malformedResult
            }
            return .observationEnded(
                generation: value.session_generation,
                sourceFrameID: value.source_frame_id
            )
        case UInt32(SC_RECEIVER_PROGRESS_EFFECT_IGNORED):
            guard let reason = PortableReceiverProgressIgnoreReason(rawValue: value.ignore_reason)
            else { throw PortableReceiverProgressError.malformedResult }
            let stage = try optionalStage(value.stage)
            return .ignored(
                generation: value.session_generation,
                reason: reason,
                stage: stage,
                sourceFrameID: optional(value.source_frame_id)
            )
        default:
            throw PortableReceiverProgressError.malformedResult
        }
    }

    static func snapshot(
        _ value: ScReceiverProgressSnapshotV1
    ) throws -> PortableReceiverProgressSnapshot {
        guard let phase = PortableReceiverProgressPhase(rawValue: value.phase),
              let bottleneckStage = PortableReceiverProgressBottleneckStage(
                rawValue: value.bottleneck_stage
              ),
              value.session_generation != 0,
              value.tracked_frames <= UInt32(SC_RECEIVER_PROGRESS_MAX_TRACKED_FRAMES),
              value.in_flight_frames <= value.tracked_frames else {
            throw PortableReceiverProgressError.malformedResult
        }
        let fatalReason = try optionalFatal(value.fatal_reason)
        guard (phase == .fatal) == (fatalReason != nil) else {
            throw PortableReceiverProgressError.malformedResult
        }
        let counts = values(value.stage_counts)
        let frameIDs = values(value.latest_source_frame_ids)
        let timestamps = values(value.latest_observed_at_us)
        let lastLatencies = transitionValues(value.last_stage_latency_us)
        let maxLatencies = transitionValues(value.max_stage_latency_us)
        let ignored = ignoredValues(value.ignored_counts)
        return PortableReceiverProgressSnapshot(
            phase: phase,
            fatalReason: fatalReason,
            generation: value.session_generation,
            phaseSinceUS: value.phase_since_us,
            phaseAgeUS: value.phase_age_us,
            latestEventAtUS: value.latest_event_at_us,
            trackedFrames: value.tracked_frames,
            inFlightFrames: value.in_flight_frames,
            stages: stageMetrics(counts: counts, frameIDs: frameIDs, timestamps: timestamps),
            transitions: PortableReceiverProgressTransitions(
                receiverCompleteToDecoderSubmit: latency(lastLatencies, maxLatencies, 0),
                decoderSubmitToDecoderOutput: latency(lastLatencies, maxLatencies, 1),
                decoderOutputToRenderCalled: latency(lastLatencies, maxLatencies, 2),
                renderCalledToPresented: latency(lastLatencies, maxLatencies, 3)
            ),
            ignoredCounts: Dictionary(uniqueKeysWithValues: zip(
                PortableReceiverProgressIgnoreReason.allCases,
                ignored
            )),
            bottleneck: PortableReceiverProgressBottleneck(
                stage: bottleneckStage,
                sourceFrameID: optional(value.bottleneck_source_frame_id),
                sinceUS: value.bottleneck_since_us,
                ageUS: value.bottleneck_age_us
            ),
            resetCount: value.reset_count,
            recoveryCount: value.recovery_count,
            fatalCount: value.fatal_count
        )
    }
}

private extension PortableReceiverProgressCodec {
    static var knownEffectFlags: UInt32 {
        UInt32(SC_RECEIVER_PROGRESS_EFFECT_FLAG_TRACKED)
            | UInt32(SC_RECEIVER_PROGRESS_EFFECT_FLAG_ANCHOR_ACTIVATED)
    }

    static func fillStage(
        _ value: inout ScReceiverProgressEventV1,
        type: UInt32,
        generation: UInt64,
        frame: UInt64,
        timestamp: UInt64
    ) {
        value.type = type
        value.session_generation = generation
        value.source_frame_id = frame
        value.observed_at_us = timestamp
    }

    static func fillLifecycle(
        _ value: inout ScReceiverProgressEventV1,
        type: UInt32,
        generation: UInt64,
        timestamp: UInt64
    ) {
        value.type = type
        value.session_generation = generation
        value.observed_at_us = timestamp
    }

    static func optional(_ value: UInt64) -> UInt64? { value == 0 ? nil : value }

    static func optionalStage(_ value: UInt32) throws -> PortableReceiverProgressStage? {
        guard value != 0 else { return nil }
        guard let stage = PortableReceiverProgressStage(rawValue: value) else {
            throw PortableReceiverProgressError.malformedResult
        }
        return stage
    }

    static func optionalFatal(_ value: UInt32) throws -> PortableReceiverProgressFatalReason? {
        guard value != 0 else { return nil }
        guard let reason = PortableReceiverProgressFatalReason(rawValue: value) else {
            throw PortableReceiverProgressError.malformedResult
        }
        return reason
    }

    static func values(_ tuple: (UInt64, UInt64, UInt64, UInt64, UInt64)) -> [UInt64] {
        [tuple.0, tuple.1, tuple.2, tuple.3, tuple.4]
    }

    static func transitionValues(_ tuple: (UInt64, UInt64, UInt64, UInt64)) -> [UInt64] {
        [tuple.0, tuple.1, tuple.2, tuple.3]
    }

    static func ignoredValues(
        _ tuple: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64)
    ) -> [UInt64] {
        [tuple.0, tuple.1, tuple.2, tuple.3, tuple.4,
         tuple.5, tuple.6, tuple.7, tuple.8]
    }

    static func stageMetrics(
        counts: [UInt64],
        frameIDs: [UInt64],
        timestamps: [UInt64]
    ) -> PortableReceiverProgressStages {
        func metric(_ index: Int) -> PortableReceiverProgressStageMetric {
            PortableReceiverProgressStageMetric(
                count: counts[index],
                latestSourceFrameID: optional(frameIDs[index]),
                latestObservedAtUS: optional(timestamps[index])
            )
        }
        return PortableReceiverProgressStages(
            receiverComplete: metric(0),
            decoderSubmit: metric(1),
            decoderOutput: metric(2),
            renderCalled: metric(3),
            presented: metric(4)
        )
    }

    static func latency(
        _ last: [UInt64],
        _ maximum: [UInt64],
        _ index: Int
    ) -> PortableReceiverProgressLatency {
        PortableReceiverProgressLatency(lastUS: last[index], maxUS: maximum[index])
    }
}
