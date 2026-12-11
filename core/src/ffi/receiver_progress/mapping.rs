use crate::receiver_progress::{
    ReceiverBottleneckStage, ReceiverFatalReason, ReceiverProgressEffect, ReceiverProgressEvent,
    ReceiverProgressIgnoreReason, ReceiverProgressPhase, ReceiverProgressSnapshot, ReceiverStage,
    SessionGeneration, SourceFrameId,
};

use super::schema::*;
use crate::ffi::SC_API_VERSION_V1;

pub(super) fn event_from_ffi(input: ScReceiverProgressEventV1) -> Option<ReceiverProgressEvent> {
    if input.reserved != 0
        || input.reserved_u64 != 0
        || input.session_generation == 0
        || input.observed_at_us == 0
        || input.anchor > 1
    {
        return None;
    }
    let generation = SessionGeneration::new(input.session_generation);
    let source_frame_id = SourceFrameId::new(input.source_frame_id);
    match input.event_type {
        SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE
            if input.source_frame_id != 0 && input.fatal_reason == 0 =>
        {
            Some(ReceiverProgressEvent::ReceiverComplete {
                generation,
                source_frame_id,
                observed_at_us: input.observed_at_us,
                anchor: input.anchor != 0,
            })
        }
        SC_RECEIVER_PROGRESS_EVENT_DECODER_SUBMIT if plain_stage_fields_are_valid(input) => {
            Some(ReceiverProgressEvent::DecoderSubmit {
                generation,
                source_frame_id,
                observed_at_us: input.observed_at_us,
            })
        }
        SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT if plain_stage_fields_are_valid(input) => {
            Some(ReceiverProgressEvent::DecoderOutput {
                generation,
                source_frame_id,
                observed_at_us: input.observed_at_us,
            })
        }
        SC_RECEIVER_PROGRESS_EVENT_RENDER_CALLED if plain_stage_fields_are_valid(input) => {
            Some(ReceiverProgressEvent::RenderCalled {
                generation,
                source_frame_id,
                observed_at_us: input.observed_at_us,
            })
        }
        SC_RECEIVER_PROGRESS_EVENT_PRESENTED if plain_stage_fields_are_valid(input) => {
            Some(ReceiverProgressEvent::Presented {
                generation,
                source_frame_id,
                observed_at_us: input.observed_at_us,
            })
        }
        SC_RECEIVER_PROGRESS_EVENT_OBSERVATION_ENDED if plain_stage_fields_are_valid(input) => {
            Some(ReceiverProgressEvent::ObservationEnded {
                generation,
                source_frame_id,
                observed_at_us: input.observed_at_us,
            })
        }
        SC_RECEIVER_PROGRESS_EVENT_AWAITING_ANCHOR if lifecycle_fields_are_valid(input) => {
            Some(ReceiverProgressEvent::AwaitingAnchor {
                generation,
                observed_at_us: input.observed_at_us,
            })
        }
        SC_RECEIVER_PROGRESS_EVENT_RECOVERY_STARTED if lifecycle_fields_are_valid(input) => {
            Some(ReceiverProgressEvent::RecoveryStarted {
                generation,
                observed_at_us: input.observed_at_us,
            })
        }
        SC_RECEIVER_PROGRESS_EVENT_FATAL if input.anchor == 0 && input.source_frame_id == 0 => {
            Some(ReceiverProgressEvent::Fatal {
                generation,
                observed_at_us: input.observed_at_us,
                reason: fatal_reason_from_ffi(input.fatal_reason)?,
            })
        }
        SC_RECEIVER_PROGRESS_EVENT_RESET if lifecycle_fields_are_valid(input) => {
            Some(ReceiverProgressEvent::Reset {
                generation,
                observed_at_us: input.observed_at_us,
            })
        }
        _ => None,
    }
}

fn plain_stage_fields_are_valid(input: ScReceiverProgressEventV1) -> bool {
    input.anchor == 0 && input.fatal_reason == 0 && input.source_frame_id != 0
}

fn lifecycle_fields_are_valid(input: ScReceiverProgressEventV1) -> bool {
    input.anchor == 0 && input.fatal_reason == 0 && input.source_frame_id == 0
}

fn fatal_reason_from_ffi(value: u32) -> Option<ReceiverFatalReason> {
    match value {
        SC_RECEIVER_PROGRESS_FATAL_DECODER => Some(ReceiverFatalReason::Decoder),
        SC_RECEIVER_PROGRESS_FATAL_RENDERER => Some(ReceiverFatalReason::Renderer),
        SC_RECEIVER_PROGRESS_FATAL_SURFACE => Some(ReceiverFatalReason::Surface),
        SC_RECEIVER_PROGRESS_FATAL_INTERNAL => Some(ReceiverFatalReason::Internal),
        _ => None,
    }
}

fn fatal_reason_value(value: ReceiverFatalReason) -> u32 {
    value as u32
}

pub(super) fn stage_value(value: ReceiverStage) -> u32 {
    value as u32
}

pub(super) fn phase_value(value: ReceiverProgressPhase) -> u32 {
    value as u32
}

fn ignore_reason_value(value: ReceiverProgressIgnoreReason) -> u32 {
    value as u32
}

pub(super) fn bottleneck_value(value: ReceiverBottleneckStage) -> u32 {
    value as u32
}

pub(super) fn effect_to_ffi(
    effect: ReceiverProgressEffect,
    generation: SessionGeneration,
    struct_size: u32,
) -> ScReceiverProgressEffectV1 {
    let mut output = ScReceiverProgressEffectV1 {
        struct_size,
        api_version: SC_API_VERSION_V1,
        effect_type: 0,
        stage: 0,
        phase: 0,
        previous_phase: 0,
        ignore_reason: 0,
        fatal_reason: 0,
        flags: 0,
        reserved: 0,
        session_generation: generation.get(),
        source_frame_id: 0,
        flushed_frames: 0,
        reserved_u64: 0,
    };
    match effect {
        ReceiverProgressEffect::StageRecorded {
            stage,
            source_frame_id,
            tracked,
            anchor_activated,
        } => {
            output.effect_type = SC_RECEIVER_PROGRESS_EFFECT_STAGE_RECORDED;
            output.stage = stage_value(stage);
            output.source_frame_id = source_frame_id.get();
            output.flags = (u32::from(tracked) * SC_RECEIVER_PROGRESS_EFFECT_FLAG_TRACKED)
                | (u32::from(anchor_activated) * SC_RECEIVER_PROGRESS_EFFECT_FLAG_ANCHOR_ACTIVATED);
        }
        ReceiverProgressEffect::PhaseChanged {
            previous,
            current,
            generation,
            flushed_frames,
        } => {
            output.effect_type = SC_RECEIVER_PROGRESS_EFFECT_PHASE_CHANGED;
            output.phase = phase_value(current);
            output.previous_phase = phase_value(previous);
            output.session_generation = generation.get();
            output.flushed_frames = flushed_frames;
        }
        ReceiverProgressEffect::FatalLatched {
            previous,
            generation,
            reason,
            flushed_frames,
        } => {
            output.effect_type = SC_RECEIVER_PROGRESS_EFFECT_FATAL_LATCHED;
            output.phase = SC_RECEIVER_PROGRESS_PHASE_FATAL;
            output.previous_phase = phase_value(previous);
            output.fatal_reason = fatal_reason_value(reason);
            output.session_generation = generation.get();
            output.flushed_frames = flushed_frames;
        }
        ReceiverProgressEffect::ObservationEnded { source_frame_id } => {
            output.effect_type = SC_RECEIVER_PROGRESS_EFFECT_OBSERVATION_ENDED;
            output.stage = SC_RECEIVER_PROGRESS_STAGE_RENDER_CALLED;
            output.source_frame_id = source_frame_id.get();
        }
        ReceiverProgressEffect::Ignored {
            reason,
            stage,
            source_frame_id,
        } => {
            output.effect_type = SC_RECEIVER_PROGRESS_EFFECT_IGNORED;
            output.ignore_reason = ignore_reason_value(reason);
            output.stage = stage.map_or(0, stage_value);
            output.source_frame_id = source_frame_id.map_or(0, SourceFrameId::get);
        }
    }
    output
}

pub(super) fn snapshot_to_ffi(
    snapshot: ReceiverProgressSnapshot,
    struct_size: u32,
) -> ScReceiverProgressSnapshotV1 {
    ScReceiverProgressSnapshotV1 {
        struct_size,
        api_version: SC_API_VERSION_V1,
        phase: phase_value(snapshot.phase),
        fatal_reason: snapshot.fatal_reason.map_or(0, fatal_reason_value),
        bottleneck_stage: bottleneck_value(snapshot.bottleneck.stage),
        tracked_frames: snapshot.tracked_frames as u32,
        in_flight_frames: snapshot.in_flight_frames as u32,
        reserved: 0,
        session_generation: snapshot.session_generation.get(),
        phase_since_us: snapshot.phase_since_us,
        phase_age_us: snapshot.phase_age_us,
        latest_event_at_us: snapshot.latest_event_at_us,
        stage_counts: snapshot.stage_counts,
        latest_source_frame_ids: snapshot.latest_source_frame_ids.map(SourceFrameId::get),
        latest_observed_at_us: snapshot.latest_observed_at_us,
        last_stage_latency_us: snapshot.last_stage_latency_us,
        max_stage_latency_us: snapshot.max_stage_latency_us,
        ignored_counts: snapshot.ignored_counts,
        bottleneck_source_frame_id: snapshot
            .bottleneck
            .source_frame_id
            .map_or(0, SourceFrameId::get),
        bottleneck_since_us: snapshot.bottleneck.since_us,
        bottleneck_age_us: snapshot.bottleneck.age_us,
        reset_count: snapshot.reset_count,
        recovery_count: snapshot.recovery_count,
        fatal_count: snapshot.fatal_count,
        reserved_u64: [0; 2],
    }
}
