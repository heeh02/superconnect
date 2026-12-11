use std::mem::size_of;

use crate::source_lifecycle::{
    SourceGeneration, SourceLifecycleEffect, SourceLifecycleEvent, SourceLifecyclePhase,
    SourceLifecycleRejection,
};

use super::super::SC_API_VERSION_V1;
use super::schema::*;

pub(super) fn event_from_ffi(event: ScSourceLifecycleEventV1) -> Option<SourceLifecycleEvent> {
    if event.reserved0 != 0 || event.reserved != 0 {
        return None;
    }
    match event.event_type {
        SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED if event.generation == 0 => {
            Some(SourceLifecycleEvent::StartRequested)
        }
        SC_SOURCE_LIFECYCLE_EVENT_STOP_REQUESTED if event.generation == 0 => {
            Some(SourceLifecycleEvent::StopRequested)
        }
        SC_SOURCE_LIFECYCLE_EVENT_STOP_DRAINED if event.generation != 0 => {
            Some(SourceLifecycleEvent::StopDrained {
                generation: SourceGeneration::new(event.generation),
            })
        }
        _ => None,
    }
}

fn rejection_value(rejection: SourceLifecycleRejection) -> u32 {
    match rejection {
        SourceLifecycleRejection::AlreadyRunning => SC_SOURCE_LIFECYCLE_REJECTION_ALREADY_RUNNING,
        SourceLifecycleRejection::GenerationExhausted => {
            SC_SOURCE_LIFECYCLE_REJECTION_GENERATION_EXHAUSTED
        }
    }
}

pub(super) fn effect_to_ffi(effect: SourceLifecycleEffect) -> ScSourceLifecycleEffectV1 {
    let mut output = ScSourceLifecycleEffectV1 {
        struct_size: size_of::<ScSourceLifecycleEffectV1>() as u32,
        api_version: SC_API_VERSION_V1,
        effect_type: 0,
        rejection: SC_SOURCE_LIFECYCLE_REJECTION_NONE,
        generation: 0,
        reserved: 0,
    };
    match effect {
        SourceLifecycleEffect::StartDrivers { generation } => {
            output.effect_type = SC_SOURCE_LIFECYCLE_EFFECT_START_DRIVERS;
            output.generation = generation.get();
        }
        SourceLifecycleEffect::StopDrivers { generation } => {
            output.effect_type = SC_SOURCE_LIFECYCLE_EFFECT_STOP_DRIVERS;
            output.generation = generation.get();
        }
        SourceLifecycleEffect::Stopped { generation } => {
            output.effect_type = SC_SOURCE_LIFECYCLE_EFFECT_STOPPED;
            output.generation = generation.map_or(0, SourceGeneration::get);
        }
        SourceLifecycleEffect::Rejected { reason, generation } => {
            output.effect_type = SC_SOURCE_LIFECYCLE_EFFECT_REJECTED;
            output.rejection = rejection_value(reason);
            output.generation = generation.map_or(0, SourceGeneration::get);
        }
    }
    output
}

pub(super) fn phase_value(phase: SourceLifecyclePhase) -> u32 {
    match phase {
        SourceLifecyclePhase::Idle => SC_SOURCE_LIFECYCLE_PHASE_IDLE,
        SourceLifecyclePhase::Running => SC_SOURCE_LIFECYCLE_PHASE_RUNNING,
        SourceLifecyclePhase::Stopping => SC_SOURCE_LIFECYCLE_PHASE_STOPPING,
        SourceLifecyclePhase::Stopped => SC_SOURCE_LIFECYCLE_PHASE_STOPPED,
    }
}
