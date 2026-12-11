import Foundation

public struct IPadReceiverProgressSnapshot: Equatable, Sendable {
    public let phase: UInt32
    public let bottleneck: UInt32
    public let trackedFrames: UInt32
    public let inFlightFrames: UInt32
    public let stageCounts: [UInt64]
    public let latestSourceFrameIDs: [UInt64]
    public let latestObservedAtUS: [UInt64]
    public let lastStageLatencyUS: [UInt64]
    public let maxStageLatencyUS: [UInt64]
    public let ignoredCounts: [UInt64]
    public let bottleneckSourceFrameID: UInt64
    public let bottleneckAgeUS: UInt64
}

/// Single-owner diagnostics over the Rust progress reducer. It exposes no way to invent Presented.
public final class IPadCanonicalReceiverProgress {
    public let generation: UInt64
    private var handle: OpaquePointer?

    public init(generation: UInt64, startedAtUS: UInt64) throws {
        try IPadCoreABI.validate()
        guard generation != 0, startedAtUS != 0 else { throw IPadCoreError.malformedFrame }
        self.generation = generation
        var config = ScReceiverProgressConfigV1()
        config.struct_size = UInt32(MemoryLayout<ScReceiverProgressConfigV1>.size)
        config.api_version = UInt32(SC_API_VERSION_V1)
        config.max_tracked_frames = UInt32(SC_RECEIVER_PROGRESS_MAX_TRACKED_FRAMES)
        config.session_generation = generation
        config.started_at_us = startedAtUS
        let status = sc_receiver_progress_new_v1(&config, &handle)
        guard status == SC_OK, handle != nil else { throw IPadCoreError.coreFailure(status) }
    }

    deinit {
        if let handle { precondition(sc_receiver_progress_free_v1(handle) == SC_OK) }
    }

    @discardableResult
    public func receiverCompleted(_ value: IPadVideoAccessUnit) throws -> Bool {
        guard value.metadataPresent, value.sourceFrameID != 0 else { return false }
        try apply(type: UInt32(SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE),
                  frameID: UInt64(value.sourceFrameID), atUS: value.receiverCompletedAtUS,
                  anchor: value.keyframe,
                  expectedType: UInt32(SC_RECEIVER_PROGRESS_EFFECT_STAGE_RECORDED),
                  expectedStage: UInt32(SC_RECEIVER_PROGRESS_STAGE_RECEIVER_COMPLETE))
        return true
    }

    public func decoderSubmitted(frameID: UInt64, atUS: UInt64) throws {
        try apply(type: UInt32(SC_RECEIVER_PROGRESS_EVENT_DECODER_SUBMIT),
                  frameID: frameID, atUS: atUS,
                  expectedType: UInt32(SC_RECEIVER_PROGRESS_EFFECT_STAGE_RECORDED),
                  expectedStage: UInt32(SC_RECEIVER_PROGRESS_STAGE_DECODER_SUBMIT))
    }

    public func decoderOutput(frameID: UInt64, atUS: UInt64) throws {
        try apply(type: UInt32(SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT),
                  frameID: frameID, atUS: atUS,
                  expectedType: UInt32(SC_RECEIVER_PROGRESS_EFFECT_STAGE_RECORDED),
                  expectedStage: UInt32(SC_RECEIVER_PROGRESS_STAGE_DECODER_OUTPUT))
    }

    public func renderCalled(frameID: UInt64, atUS: UInt64) throws {
        try apply(type: UInt32(SC_RECEIVER_PROGRESS_EVENT_RENDER_CALLED),
                  frameID: frameID, atUS: atUS,
                  expectedType: UInt32(SC_RECEIVER_PROGRESS_EFFECT_STAGE_RECORDED),
                  expectedStage: UInt32(SC_RECEIVER_PROGRESS_STAGE_RENDER_CALLED))
    }

    public func observationEnded(frameID: UInt64, atUS: UInt64) throws {
        try apply(type: UInt32(SC_RECEIVER_PROGRESS_EVENT_OBSERVATION_ENDED),
                  frameID: frameID, atUS: atUS,
                  expectedType: UInt32(SC_RECEIVER_PROGRESS_EFFECT_OBSERVATION_ENDED),
                  expectedStage: UInt32(SC_RECEIVER_PROGRESS_STAGE_RENDER_CALLED))
    }

    public func fatalDecoder(atUS: UInt64) throws {
        try apply(type: UInt32(SC_RECEIVER_PROGRESS_EVENT_FATAL), atUS: atUS,
                  fatalReason: UInt32(SC_RECEIVER_PROGRESS_FATAL_DECODER),
                  expectedType: UInt32(SC_RECEIVER_PROGRESS_EFFECT_FATAL_LATCHED))
    }

    public func fatalRenderer(atUS: UInt64) throws {
        try apply(type: UInt32(SC_RECEIVER_PROGRESS_EVENT_FATAL), atUS: atUS,
                  fatalReason: UInt32(SC_RECEIVER_PROGRESS_FATAL_RENDERER),
                  expectedType: UInt32(SC_RECEIVER_PROGRESS_EFFECT_FATAL_LATCHED))
    }

    public func snapshot(atUS: UInt64) throws -> IPadReceiverProgressSnapshot {
        guard let handle, atUS != 0 else { throw IPadCoreError.malformedFrame }
        var output = ScReceiverProgressSnapshotV1()
        output.struct_size = UInt32(MemoryLayout<ScReceiverProgressSnapshotV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        let status = sc_receiver_progress_snapshot_v1(handle, atUS, &output)
        guard status == SC_OK, output.struct_size == MemoryLayout<ScReceiverProgressSnapshotV1>.size,
              output.api_version == UInt32(SC_API_VERSION_V1),
              output.session_generation == generation else {
            throw IPadCoreError.coreFailure(status == SC_OK ? Int32(SC_INTERNAL_ERROR) : status)
        }
        return IPadReceiverProgressSnapshot(
            phase: output.phase, bottleneck: output.bottleneck_stage,
            trackedFrames: output.tracked_frames, inFlightFrames: output.in_flight_frames,
            stageCounts: Self.values(&output.stage_counts),
            latestSourceFrameIDs: Self.values(&output.latest_source_frame_ids),
            latestObservedAtUS: Self.values(&output.latest_observed_at_us),
            lastStageLatencyUS: Self.values(&output.last_stage_latency_us),
            maxStageLatencyUS: Self.values(&output.max_stage_latency_us),
            ignoredCounts: Self.values(&output.ignored_counts),
            bottleneckSourceFrameID: output.bottleneck_source_frame_id,
            bottleneckAgeUS: output.bottleneck_age_us)
    }

    public static func nowUS() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds / 1_000
    }
}

private extension IPadCanonicalReceiverProgress {
    func apply(
        type: UInt32, frameID: UInt64 = 0, atUS: UInt64,
        anchor: Bool = false, fatalReason: UInt32 = 0,
        expectedType: UInt32, expectedStage: UInt32 = 0
    ) throws {
        guard let handle, atUS != 0 else { throw IPadCoreError.malformedFrame }
        var event = ScReceiverProgressEventV1()
        event.struct_size = UInt32(MemoryLayout<ScReceiverProgressEventV1>.size)
        event.api_version = UInt32(SC_API_VERSION_V1)
        event.type = type
        event.anchor = anchor ? 1 : 0
        event.fatal_reason = fatalReason
        event.session_generation = generation
        event.source_frame_id = frameID
        event.observed_at_us = atUS
        var output = ScReceiverProgressEffectV1()
        output.struct_size = UInt32(MemoryLayout<ScReceiverProgressEffectV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        let status = sc_receiver_progress_apply_v1(handle, &event, &output)
        guard status == SC_OK, output.struct_size == MemoryLayout<ScReceiverProgressEffectV1>.size,
              output.api_version == UInt32(SC_API_VERSION_V1), output.reserved == 0,
              output.reserved_u64 == 0, output.type == expectedType,
              output.stage == expectedStage, output.session_generation == generation,
              output.source_frame_id == frameID else {
            throw IPadCoreError.coreFailure(status == SC_OK ? Int32(SC_INTERNAL_ERROR) : status)
        }
    }

    static func values<T>(_ tuple: inout T) -> [UInt64] {
        withUnsafeBytes(of: &tuple) { Array($0.bindMemory(to: UInt64.self)) }
    }
}
