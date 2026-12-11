use std::mem::size_of;
use std::ptr;

use crate::media_ledger::{SourceFrameId, StreamGeneration};
use crate::media_recovery::{
    AnchorBarrier, MediaRecoveryConfig, MediaRecoveryEffect, MediaRecoveryEvent,
    MediaRecoveryFallbackReason, MediaRecoveryState, RecoveryId, RecoveryTimerId,
    ScMediaRecovery as CoreMediaRecovery, MAX_MEDIA_RECOVERY_EFFECTS,
};

use super::{
    byte_ranges_are_disjoint, checked_byte_range, ffi_guard, pointer_is_aligned,
    versioned_pointer_status, ScStatus, SC_API_VERSION_V1, SC_BUFFER_TOO_SMALL, SC_INTERNAL_ERROR,
    SC_INVALID_ARGUMENT, SC_OK,
};

mod types;
mod wire_api;
mod receiver;
pub use types::*;
pub use wire_api::*;
pub use receiver::*;

fn handle_range(handle: *const ScMediaRecoveryV1) -> Option<(usize, usize)> {
    checked_byte_range(handle.cast::<u8>(), size_of::<ScMediaRecoveryV1>())
}

fn all_zero(values: &[u64]) -> bool {
    values.iter().all(|value| *value == 0)
}

fn barrier_from_ffi(value: u32) -> Option<AnchorBarrier> {
    match value {
        SC_MEDIA_RECOVERY_BARRIER_RECEIVER_ACCEPTANCE => Some(AnchorBarrier::ReceiverAcceptance),
        SC_MEDIA_RECOVERY_BARRIER_RECEIVER_OUTPUT => Some(AnchorBarrier::ReceiverOutput),
        _ => None,
    }
}

fn event_from_ffi(event: ScMediaRecoveryEventV1) -> Option<MediaRecoveryEvent> {
    if event.reserved_u32 != 0 || event.reserved != 0 || event.generation == 0 {
        return None;
    }
    let generation = StreamGeneration::new(event.generation);
    let ids = [event.recovery_id, event.timer_id, event.source_frame_id];
    match event.event_type {
        SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED if all_zero(&ids) => {
            Some(MediaRecoveryEvent::LossDetected { generation })
        }
        SC_MEDIA_RECOVERY_EVENT_ANCHOR_PREPARED
            if event.recovery_id != 0 && event.timer_id == 0 && event.source_frame_id != 0 =>
        {
            Some(MediaRecoveryEvent::AnchorPrepared {
                generation,
                recovery_id: RecoveryId::new(event.recovery_id)?,
                source_frame_id: SourceFrameId::new(event.source_frame_id),
            })
        }
        SC_MEDIA_RECOVERY_EVENT_LOCAL_SUBMITTED
            if event.recovery_id != 0 && event.timer_id == 0 && event.source_frame_id != 0 =>
        {
            Some(MediaRecoveryEvent::LocalSubmitted {
                generation,
                recovery_id: RecoveryId::new(event.recovery_id)?,
                source_frame_id: SourceFrameId::new(event.source_frame_id),
            })
        }
        SC_MEDIA_RECOVERY_EVENT_RECEIVER_ACCEPTED
            if event.recovery_id != 0 && event.timer_id == 0 && event.source_frame_id != 0 =>
        {
            Some(MediaRecoveryEvent::ReceiverAccepted {
                generation,
                recovery_id: RecoveryId::new(event.recovery_id)?,
                source_frame_id: SourceFrameId::new(event.source_frame_id),
            })
        }
        SC_MEDIA_RECOVERY_EVENT_RECEIVER_OUTPUT
            if event.recovery_id != 0 && event.timer_id == 0 && event.source_frame_id != 0 =>
        {
            Some(MediaRecoveryEvent::ReceiverOutput {
                generation,
                recovery_id: RecoveryId::new(event.recovery_id)?,
                source_frame_id: SourceFrameId::new(event.source_frame_id),
            })
        }
        SC_MEDIA_RECOVERY_EVENT_TIMEOUT
            if event.recovery_id != 0 && event.timer_id != 0 && event.source_frame_id == 0 =>
        {
            Some(MediaRecoveryEvent::Timeout {
                generation,
                recovery_id: RecoveryId::new(event.recovery_id)?,
                timer_id: RecoveryTimerId::new(event.timer_id)?,
            })
        }
        SC_MEDIA_RECOVERY_EVENT_STREAM_GENERATION_CHANGED if all_zero(&ids) => {
            Some(MediaRecoveryEvent::StreamGenerationChanged { generation })
        }
        SC_MEDIA_RECOVERY_EVENT_ROUTE_UNAVAILABLE if all_zero(&ids) => {
            Some(MediaRecoveryEvent::RouteUnavailable { generation })
        }
        _ => None,
    }
}

fn blank_effect(effect_type: u32) -> ScMediaRecoveryEffectV1 {
    ScMediaRecoveryEffectV1 {
        struct_size: size_of::<ScMediaRecoveryEffectV1>() as u32,
        api_version: SC_API_VERSION_V1,
        effect_type,
        value: 0,
        generation: 0,
        recovery_id: 0,
        timer_id: 0,
        source_frame_id: 0,
        reserved: 0,
    }
}

fn state_to_ffi(state: MediaRecoveryState) -> u32 {
    match state {
        MediaRecoveryState::Active => SC_MEDIA_RECOVERY_STATE_ACTIVE,
        MediaRecoveryState::AnchorRequested => SC_MEDIA_RECOVERY_STATE_ANCHOR_REQUESTED,
        MediaRecoveryState::AwaitingLocalSubmission => {
            SC_MEDIA_RECOVERY_STATE_AWAITING_LOCAL_SUBMISSION
        }
        MediaRecoveryState::AwaitingReceiverAcceptance => {
            SC_MEDIA_RECOVERY_STATE_AWAITING_RECEIVER_ACCEPTANCE
        }
        MediaRecoveryState::AwaitingAnchorOutput => SC_MEDIA_RECOVERY_STATE_AWAITING_ANCHOR_OUTPUT,
        MediaRecoveryState::FallbackReliable => SC_MEDIA_RECOVERY_STATE_FALLBACK_RELIABLE,
    }
}

fn fallback_to_ffi(reason: MediaRecoveryFallbackReason) -> u32 {
    match reason {
        MediaRecoveryFallbackReason::AttemptsExhausted => {
            SC_MEDIA_RECOVERY_FALLBACK_ATTEMPTS_EXHAUSTED
        }
        MediaRecoveryFallbackReason::IdentifierExhausted => {
            SC_MEDIA_RECOVERY_FALLBACK_IDENTIFIER_EXHAUSTED
        }
        MediaRecoveryFallbackReason::RouteUnavailable => {
            SC_MEDIA_RECOVERY_FALLBACK_ROUTE_UNAVAILABLE
        }
    }
}

fn effect_to_ffi(effect: MediaRecoveryEffect) -> ScMediaRecoveryEffectV1 {
    match effect {
        MediaRecoveryEffect::PauseAuxiliary {
            generation,
            recovery_id,
        } => {
            let mut output = blank_effect(SC_MEDIA_RECOVERY_EFFECT_PAUSE_AUXILIARY);
            output.generation = generation.get();
            output.recovery_id = recovery_id.get();
            output
        }
        MediaRecoveryEffect::RequestReliableAnchor {
            generation,
            recovery_id,
            attempt,
        } => {
            let mut output = blank_effect(SC_MEDIA_RECOVERY_EFFECT_REQUEST_RELIABLE_ANCHOR);
            output.value = attempt as u32;
            output.generation = generation.get();
            output.recovery_id = recovery_id.get();
            output
        }
        MediaRecoveryEffect::SubmitReliableAnchor {
            generation,
            recovery_id,
            source_frame_id,
        } => {
            let mut output = blank_effect(SC_MEDIA_RECOVERY_EFFECT_SUBMIT_RELIABLE_ANCHOR);
            output.generation = generation.get();
            output.recovery_id = recovery_id.get();
            output.source_frame_id = source_frame_id.get();
            output
        }
        MediaRecoveryEffect::ArmTimeout {
            generation,
            recovery_id,
            timer_id,
            attempt,
        } => {
            let mut output = blank_effect(SC_MEDIA_RECOVERY_EFFECT_ARM_TIMEOUT);
            output.value = attempt as u32;
            output.generation = generation.get();
            output.recovery_id = recovery_id.get();
            output.timer_id = timer_id.get();
            output
        }
        MediaRecoveryEffect::CancelTimeout {
            generation,
            recovery_id,
            timer_id,
        } => {
            let mut output = blank_effect(SC_MEDIA_RECOVERY_EFFECT_CANCEL_TIMEOUT);
            output.generation = generation.get();
            output.recovery_id = recovery_id.get();
            output.timer_id = timer_id.get();
            output
        }
        MediaRecoveryEffect::ResumeAuxiliary {
            generation,
            recovery_id,
            source_frame_id,
        } => {
            let mut output = blank_effect(SC_MEDIA_RECOVERY_EFFECT_RESUME_AUXILIARY);
            output.generation = generation.get();
            output.recovery_id = recovery_id.get();
            output.source_frame_id = source_frame_id.get();
            output
        }
        MediaRecoveryEffect::FallbackReliable {
            generation,
            recovery_id,
            reason,
        } => {
            let mut output = blank_effect(SC_MEDIA_RECOVERY_EFFECT_FALLBACK_RELIABLE);
            output.value = fallback_to_ffi(reason);
            output.generation = generation.get();
            output.recovery_id = recovery_id.map_or(0, RecoveryId::get);
            output
        }
        MediaRecoveryEffect::NotifyRecovered {
            generation,
            recovery_id,
            source_frame_id,
        } => {
            let mut output = blank_effect(SC_MEDIA_RECOVERY_EFFECT_NOTIFY_RECOVERED);
            output.generation = generation.get();
            output.recovery_id = recovery_id.get();
            output.source_frame_id = source_frame_id.get();
            output
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn sc_media_recovery_new_v1(
    config: *const ScMediaRecoveryConfigV1,
    output: *mut *mut ScMediaRecoveryV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        let status = versioned_pointer_status(config);
        if status != SC_OK {
            return status;
        }
        if output.is_null() || !pointer_is_aligned(output) {
            return SC_INVALID_ARGUMENT;
        }
        let Some(config_range) =
            checked_byte_range(config.cast::<u8>(), size_of::<ScMediaRecoveryConfigV1>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(output_range) = checked_byte_range(output.cast::<u8>(), size_of::<*mut u8>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[config_range, output_range]) {
            return SC_INVALID_ARGUMENT;
        }
        output.write(ptr::null_mut());
        let config = config.read();
        if config.reserved != 0
            || config.stream_generation == 0
            || config.first_recovery_id == 0
            || config.first_timer_id == 0
            || config.max_attempts == 0
            || config.max_attempts > SC_MEDIA_RECOVERY_MAX_ATTEMPTS
        {
            return SC_INVALID_ARGUMENT;
        }
        let Some(barrier) = barrier_from_ffi(config.barrier) else {
            return SC_INVALID_ARGUMENT;
        };
        let Ok(safe_config) = MediaRecoveryConfig::new(
            barrier,
            config.max_attempts as u8,
            config.first_recovery_id,
            config.first_timer_id,
        ) else {
            return SC_INVALID_ARGUMENT;
        };
        let Ok(inner) =
            CoreMediaRecovery::new(safe_config, StreamGeneration::new(config.stream_generation))
        else {
            return SC_INVALID_ARGUMENT;
        };
        output.write(Box::into_raw(Box::new(ScMediaRecoveryV1 { inner })));
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_media_recovery_free_v1(recovery: *mut ScMediaRecoveryV1) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if recovery.is_null() {
            return SC_OK;
        }
        if !pointer_is_aligned(recovery) {
            return SC_INVALID_ARGUMENT;
        }
        drop(Box::from_raw(recovery));
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_media_recovery_apply_v1(
    recovery: *mut ScMediaRecoveryV1,
    event: *const ScMediaRecoveryEventV1,
    effects: *mut ScMediaRecoveryEffectV1,
    effect_capacity: u32,
    effect_count: *mut u32,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if recovery.is_null() || !pointer_is_aligned(recovery) {
            return SC_INVALID_ARGUMENT;
        }
        let status = versioned_pointer_status(event);
        if status != SC_OK {
            return status;
        }
        if effect_count.is_null() || !pointer_is_aligned(effect_count) {
            return SC_INVALID_ARGUMENT;
        }
        let Some(recovery_range) = handle_range(recovery) else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(event_range) =
            checked_byte_range(event.cast::<u8>(), size_of::<ScMediaRecoveryEventV1>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(count_range) = checked_byte_range(effect_count.cast::<u8>(), size_of::<u32>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[recovery_range, event_range, count_range]) {
            return SC_INVALID_ARGUMENT;
        }
        effect_count.write(0);
        let Some(event) = event_from_ffi(event.read()) else {
            return SC_INVALID_ARGUMENT;
        };
        if effect_capacity < SC_MEDIA_RECOVERY_MAX_EFFECTS {
            effect_count.write(SC_MEDIA_RECOVERY_MAX_EFFECTS);
            return SC_BUFFER_TOO_SMALL;
        }
        if effects.is_null() || !pointer_is_aligned(effects) {
            return SC_INVALID_ARGUMENT;
        }
        let Some(effects_bytes) =
            size_of::<ScMediaRecoveryEffectV1>().checked_mul(MAX_MEDIA_RECOVERY_EFFECTS)
        else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(effects_range) = checked_byte_range(effects.cast::<u8>(), effects_bytes) else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[recovery_range, event_range, effects_range, count_range]) {
            return SC_INVALID_ARGUMENT;
        }

        let emitted = (&mut *recovery).inner.apply(event);
        if emitted.len() > MAX_MEDIA_RECOVERY_EFFECTS {
            return SC_INTERNAL_ERROR;
        }
        let emitted_count = emitted.len() as u32;
        for (index, effect) in emitted.iter().copied().enumerate() {
            effects.add(index).write(effect_to_ffi(effect));
        }
        effect_count.write(emitted_count);
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_media_recovery_snapshot_v1(
    recovery: *const ScMediaRecoveryV1,
    output: *mut ScMediaRecoverySnapshotV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if recovery.is_null() || !pointer_is_aligned(recovery) {
            return SC_INVALID_ARGUMENT;
        }
        let status = versioned_pointer_status(output);
        if status != SC_OK {
            return status;
        }
        let Some(recovery_range) = handle_range(recovery) else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(output_range) =
            checked_byte_range(output.cast::<u8>(), size_of::<ScMediaRecoverySnapshotV1>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[recovery_range, output_range]) {
            return SC_INVALID_ARGUMENT;
        }
        let struct_size = output.cast::<u32>().read_unaligned();
        let snapshot = (&*recovery).inner.snapshot();
        output.write(ScMediaRecoverySnapshotV1 {
            struct_size,
            api_version: SC_API_VERSION_V1,
            state: state_to_ffi(snapshot.state),
            auxiliary_active: u32::from(snapshot.auxiliary_active),
            generation: snapshot.generation.get(),
            recovery_id: snapshot.recovery_id.map_or(0, RecoveryId::get),
            timer_id: snapshot.timer_id.map_or(0, RecoveryTimerId::get),
            source_frame_id: snapshot.source_frame_id.map_or(0, SourceFrameId::get),
            attempt: snapshot.attempt.map_or(0, u32::from),
            reserved: 0,
        });
        SC_OK
    })
}
