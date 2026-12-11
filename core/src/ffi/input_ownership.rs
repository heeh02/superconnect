use std::mem::size_of;
use std::ptr;

use crate::input_ownership::{
    DriverOperationId, InputKind, InputOwnershipConfig, InputOwnershipEffect, InputOwnershipEvent,
    InputOwnershipFatalReason, InputOwnershipState, InputSequence, RemoteResetId, ResetSendOutcome,
    ScInputOwnership, SessionGeneration, MAX_INPUT_OWNERSHIP_EFFECTS,
};

use super::{
    byte_ranges_are_disjoint, checked_byte_range, ffi_guard, pointer_is_aligned,
    versioned_pointer_status, ScStatus, SC_API_VERSION_V1, SC_BUFFER_TOO_SMALL, SC_INTERNAL_ERROR,
    SC_INVALID_ARGUMENT, SC_OK,
};

mod wire_api;
pub use wire_api::*;

pub const SC_INPUT_OWNERSHIP_MAX_EFFECTS: u32 = MAX_INPUT_OWNERSHIP_EFFECTS as u32;

pub const SC_INPUT_OWNERSHIP_EVENT_BEGIN: u32 = 1;
pub const SC_INPUT_OWNERSHIP_EVENT_DRIVER_READY: u32 = 2;
pub const SC_INPUT_OWNERSHIP_EVENT_DRIVER_FAILED: u32 = 3;
pub const SC_INPUT_OWNERSHIP_EVENT_INPUT: u32 = 4;
pub const SC_INPUT_OWNERSHIP_EVENT_ESCAPE_GESTURE: u32 = 5;
pub const SC_INPUT_OWNERSHIP_EVENT_RELEASE_REQUESTED: u32 = 6;
pub const SC_INPUT_OWNERSHIP_EVENT_CONNECTION_LOST: u32 = 7;
pub const SC_INPUT_OWNERSHIP_EVENT_DRIVER_RELEASED: u32 = 8;
pub const SC_INPUT_OWNERSHIP_EVENT_RESET_SEND_SETTLED: u32 = 9;

pub const SC_INPUT_OWNERSHIP_EFFECT_INSTALL_DRIVER: u32 = 1;
pub const SC_INPUT_OWNERSHIP_EFFECT_FORWARD_INPUT: u32 = 2;
pub const SC_INPUT_OWNERSHIP_EFFECT_SEND_REMOTE_RESET: u32 = 3;
pub const SC_INPUT_OWNERSHIP_EFFECT_RELEASE_DRIVER: u32 = 4;
pub const SC_INPUT_OWNERSHIP_EFFECT_OWNERSHIP_CHANGED: u32 = 5;
pub const SC_INPUT_OWNERSHIP_EFFECT_FATAL: u32 = 6;

pub const SC_INPUT_OWNERSHIP_KIND_KEY: u32 = 1;
pub const SC_INPUT_OWNERSHIP_KIND_POINTER: u32 = 2;

pub const SC_INPUT_OWNERSHIP_RESET_SENT: u32 = 1;
pub const SC_INPUT_OWNERSHIP_RESET_TRANSPORT_UNAVAILABLE: u32 = 2;

pub const SC_INPUT_OWNERSHIP_STATE_LOCAL: u32 = 0;
pub const SC_INPUT_OWNERSHIP_STATE_ARMING: u32 = 1;
pub const SC_INPUT_OWNERSHIP_STATE_REMOTE: u32 = 2;
pub const SC_INPUT_OWNERSHIP_STATE_RELEASING: u32 = 3;

pub const SC_INPUT_OWNERSHIP_FATAL_DRIVER_FAILED: u32 = 1;
pub const SC_INPUT_OWNERSHIP_FATAL_ACTION_ID_EXHAUSTED: u32 = 2;
pub const SC_INPUT_OWNERSHIP_FATAL_INPUT_SEQUENCE_EXHAUSTED: u32 = 3;

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScInputOwnershipConfigV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub first_action_id: u64,
    pub reserved: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScInputOwnershipEventV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub event_type: u32,
    pub value: u32,
    pub generation: u64,
    pub sequence: u64,
    pub driver_operation_id: u64,
    pub remote_reset_id: u64,
    pub reserved: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScInputOwnershipEffectV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub effect_type: u32,
    pub value: u32,
    pub generation: u64,
    pub sequence: u64,
    pub driver_operation_id: u64,
    pub remote_reset_id: u64,
    pub reserved: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScInputOwnershipSnapshotV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub state: u32,
    pub reserved: u32,
    pub active_generation: u64,
}

#[repr(C)]
pub struct ScInputOwnershipV1 {
    inner: ScInputOwnership,
}

fn handle_range(handle: *const ScInputOwnershipV1) -> Option<(usize, usize)> {
    checked_byte_range(handle.cast::<u8>(), size_of::<ScInputOwnershipV1>())
}

fn all_zero(values: &[u64]) -> bool {
    values.iter().all(|value| *value == 0)
}

fn input_kind(value: u32) -> Option<InputKind> {
    match value {
        SC_INPUT_OWNERSHIP_KIND_KEY => Some(InputKind::Key),
        SC_INPUT_OWNERSHIP_KIND_POINTER => Some(InputKind::Pointer),
        _ => None,
    }
}

fn reset_outcome(value: u32) -> Option<ResetSendOutcome> {
    match value {
        SC_INPUT_OWNERSHIP_RESET_SENT => Some(ResetSendOutcome::Sent),
        SC_INPUT_OWNERSHIP_RESET_TRANSPORT_UNAVAILABLE => {
            Some(ResetSendOutcome::TransportUnavailable)
        }
        _ => None,
    }
}

fn event_from_ffi(event: ScInputOwnershipEventV1) -> Option<InputOwnershipEvent> {
    if event.reserved != 0 || event.generation == 0 {
        return None;
    }
    let generation = SessionGeneration::new(event.generation);
    let ids = [
        event.sequence,
        event.driver_operation_id,
        event.remote_reset_id,
    ];
    match event.event_type {
        SC_INPUT_OWNERSHIP_EVENT_BEGIN if event.value == 0 && all_zero(&ids) => {
            Some(InputOwnershipEvent::Begin { generation })
        }
        SC_INPUT_OWNERSHIP_EVENT_DRIVER_READY
            if event.value == 0
                && event.driver_operation_id != 0
                && event.sequence == 0
                && event.remote_reset_id == 0 =>
        {
            Some(InputOwnershipEvent::DriverReady {
                generation,
                driver_id: DriverOperationId::new(event.driver_operation_id)?,
            })
        }
        SC_INPUT_OWNERSHIP_EVENT_DRIVER_FAILED
            if event.value == 0
                && event.driver_operation_id != 0
                && event.sequence == 0
                && event.remote_reset_id == 0 =>
        {
            Some(InputOwnershipEvent::DriverFailed {
                generation,
                driver_id: DriverOperationId::new(event.driver_operation_id)?,
            })
        }
        SC_INPUT_OWNERSHIP_EVENT_INPUT
            if event.sequence != 0
                && event.driver_operation_id == 0
                && event.remote_reset_id == 0 =>
        {
            Some(InputOwnershipEvent::InputKeyOrPointer {
                generation,
                sequence: InputSequence::new(event.sequence)?,
                kind: input_kind(event.value)?,
            })
        }
        SC_INPUT_OWNERSHIP_EVENT_ESCAPE_GESTURE if event.value == 0 && all_zero(&ids) => {
            Some(InputOwnershipEvent::EscapeGesture { generation })
        }
        SC_INPUT_OWNERSHIP_EVENT_RELEASE_REQUESTED if event.value == 0 && all_zero(&ids) => {
            Some(InputOwnershipEvent::ReleaseRequested { generation })
        }
        SC_INPUT_OWNERSHIP_EVENT_CONNECTION_LOST if event.value == 0 && all_zero(&ids) => {
            Some(InputOwnershipEvent::ConnectionLost { generation })
        }
        SC_INPUT_OWNERSHIP_EVENT_DRIVER_RELEASED
            if event.value == 0
                && event.driver_operation_id != 0
                && event.sequence == 0
                && event.remote_reset_id == 0 =>
        {
            Some(InputOwnershipEvent::DriverReleased {
                generation,
                driver_id: DriverOperationId::new(event.driver_operation_id)?,
            })
        }
        SC_INPUT_OWNERSHIP_EVENT_RESET_SEND_SETTLED
            if event.sequence == 0
                && event.driver_operation_id == 0
                && event.remote_reset_id != 0 =>
        {
            Some(InputOwnershipEvent::ResetSendSettled {
                generation,
                reset_id: RemoteResetId::new(event.remote_reset_id)?,
                outcome: reset_outcome(event.value)?,
            })
        }
        _ => None,
    }
}

fn blank_effect(effect_type: u32) -> ScInputOwnershipEffectV1 {
    ScInputOwnershipEffectV1 {
        struct_size: size_of::<ScInputOwnershipEffectV1>() as u32,
        api_version: SC_API_VERSION_V1,
        effect_type,
        value: 0,
        generation: 0,
        sequence: 0,
        driver_operation_id: 0,
        remote_reset_id: 0,
        reserved: 0,
    }
}

fn state_value(state: InputOwnershipState) -> u32 {
    match state {
        InputOwnershipState::Local => SC_INPUT_OWNERSHIP_STATE_LOCAL,
        InputOwnershipState::Arming => SC_INPUT_OWNERSHIP_STATE_ARMING,
        InputOwnershipState::Remote => SC_INPUT_OWNERSHIP_STATE_REMOTE,
        InputOwnershipState::Releasing => SC_INPUT_OWNERSHIP_STATE_RELEASING,
    }
}

fn kind_value(kind: InputKind) -> u32 {
    match kind {
        InputKind::Key => SC_INPUT_OWNERSHIP_KIND_KEY,
        InputKind::Pointer => SC_INPUT_OWNERSHIP_KIND_POINTER,
    }
}

fn fatal_value(reason: InputOwnershipFatalReason) -> u32 {
    match reason {
        InputOwnershipFatalReason::DriverFailed => SC_INPUT_OWNERSHIP_FATAL_DRIVER_FAILED,
        InputOwnershipFatalReason::ActionIdExhausted => {
            SC_INPUT_OWNERSHIP_FATAL_ACTION_ID_EXHAUSTED
        }
        InputOwnershipFatalReason::InputSequenceExhausted => {
            SC_INPUT_OWNERSHIP_FATAL_INPUT_SEQUENCE_EXHAUSTED
        }
    }
}

fn effect_to_ffi(effect: InputOwnershipEffect) -> ScInputOwnershipEffectV1 {
    match effect {
        InputOwnershipEffect::InstallDriver {
            generation,
            driver_id,
        } => {
            let mut output = blank_effect(SC_INPUT_OWNERSHIP_EFFECT_INSTALL_DRIVER);
            output.generation = generation.get();
            output.driver_operation_id = driver_id.get();
            output
        }
        InputOwnershipEffect::ForwardInput {
            generation,
            sequence,
            kind,
        } => {
            let mut output = blank_effect(SC_INPUT_OWNERSHIP_EFFECT_FORWARD_INPUT);
            output.value = kind_value(kind);
            output.generation = generation.get();
            output.sequence = sequence.get();
            output
        }
        InputOwnershipEffect::SendRemoteReset {
            generation,
            reset_id,
        } => {
            let mut output = blank_effect(SC_INPUT_OWNERSHIP_EFFECT_SEND_REMOTE_RESET);
            output.generation = generation.get();
            output.remote_reset_id = reset_id.get();
            output
        }
        InputOwnershipEffect::ReleaseDriver {
            generation,
            driver_id,
        } => {
            let mut output = blank_effect(SC_INPUT_OWNERSHIP_EFFECT_RELEASE_DRIVER);
            output.generation = generation.get();
            output.driver_operation_id = driver_id.get();
            output
        }
        InputOwnershipEffect::OwnershipChanged { generation, state } => {
            let mut output = blank_effect(SC_INPUT_OWNERSHIP_EFFECT_OWNERSHIP_CHANGED);
            output.value = state_value(state);
            output.generation = generation.get();
            output
        }
        InputOwnershipEffect::Fatal { generation, reason } => {
            let mut output = blank_effect(SC_INPUT_OWNERSHIP_EFFECT_FATAL);
            output.value = fatal_value(reason);
            output.generation = generation.map_or(0, SessionGeneration::get);
            output
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn sc_input_ownership_new_v1(
    config: *const ScInputOwnershipConfigV1,
    output: *mut *mut ScInputOwnershipV1,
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
            checked_byte_range(config.cast::<u8>(), size_of::<ScInputOwnershipConfigV1>())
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
        if config.reserved != 0 {
            return SC_INVALID_ARGUMENT;
        }
        let Ok(config) = InputOwnershipConfig::new(config.first_action_id) else {
            return SC_INVALID_ARGUMENT;
        };
        output.write(Box::into_raw(Box::new(ScInputOwnershipV1 {
            inner: ScInputOwnership::new(config),
        })));
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_input_ownership_free_v1(
    ownership: *mut ScInputOwnershipV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if ownership.is_null() {
            return SC_OK;
        }
        if !pointer_is_aligned(ownership) {
            return SC_INVALID_ARGUMENT;
        }
        drop(Box::from_raw(ownership));
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_input_ownership_apply_v1(
    ownership: *mut ScInputOwnershipV1,
    event: *const ScInputOwnershipEventV1,
    effects: *mut ScInputOwnershipEffectV1,
    effect_capacity: u32,
    effect_count: *mut u32,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if ownership.is_null() || !pointer_is_aligned(ownership) {
            return SC_INVALID_ARGUMENT;
        }
        let status = versioned_pointer_status(event);
        if status != SC_OK {
            return status;
        }
        if effect_count.is_null() || !pointer_is_aligned(effect_count) {
            return SC_INVALID_ARGUMENT;
        }
        let Some(ownership_range) = handle_range(ownership) else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(event_range) =
            checked_byte_range(event.cast::<u8>(), size_of::<ScInputOwnershipEventV1>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(count_range) = checked_byte_range(effect_count.cast::<u8>(), size_of::<u32>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[ownership_range, event_range, count_range]) {
            return SC_INVALID_ARGUMENT;
        }
        effect_count.write(0);
        let Some(event) = event_from_ffi(event.read()) else {
            return SC_INVALID_ARGUMENT;
        };
        if effect_capacity < SC_INPUT_OWNERSHIP_MAX_EFFECTS {
            effect_count.write(SC_INPUT_OWNERSHIP_MAX_EFFECTS);
            return SC_BUFFER_TOO_SMALL;
        }
        if effects.is_null() || !pointer_is_aligned(effects) {
            return SC_INVALID_ARGUMENT;
        }
        let Some(effects_bytes) =
            size_of::<ScInputOwnershipEffectV1>().checked_mul(MAX_INPUT_OWNERSHIP_EFFECTS)
        else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(effects_range) = checked_byte_range(effects.cast::<u8>(), effects_bytes) else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[ownership_range, event_range, effects_range, count_range]) {
            return SC_INVALID_ARGUMENT;
        }

        let emitted = (&mut *ownership).inner.apply(event);
        if emitted.len() > MAX_INPUT_OWNERSHIP_EFFECTS {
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
pub unsafe extern "C" fn sc_input_ownership_snapshot_v1(
    ownership: *const ScInputOwnershipV1,
    output: *mut ScInputOwnershipSnapshotV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if ownership.is_null() || !pointer_is_aligned(ownership) {
            return SC_INVALID_ARGUMENT;
        }
        let status = versioned_pointer_status(output);
        if status != SC_OK {
            return status;
        }
        let Some(ownership_range) = handle_range(ownership) else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(output_range) =
            checked_byte_range(output.cast::<u8>(), size_of::<ScInputOwnershipSnapshotV1>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[ownership_range, output_range]) {
            return SC_INVALID_ARGUMENT;
        }
        let struct_size = output.cast::<u32>().read_unaligned();
        let ownership = &*ownership;
        output.write(ScInputOwnershipSnapshotV1 {
            struct_size,
            api_version: SC_API_VERSION_V1,
            state: state_value(ownership.inner.state()),
            reserved: 0,
            active_generation: ownership
                .inner
                .active_generation()
                .map_or(0, SessionGeneration::get),
        });
        SC_OK
    })
}
