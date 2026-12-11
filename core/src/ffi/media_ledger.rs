use crate::media_ledger::{
    AuTerminal, AuToken, DropReason, EncodedAuFact, GenerationChange, MediaLedgerError,
    MediaLedgerEvent, MediaLedgerOutcome, ScMediaLedger as CoreMediaLedger, SourceFrameId,
    StreamGeneration, MAX_PENDING_AUS,
};

use super::SC_API_VERSION_V1;

mod api;

pub use api::*;

pub const SC_MEDIA_LEDGER_MAX_PENDING: u32 = MAX_PENDING_AUS as u32;

pub const SC_MEDIA_LEDGER_EVENT_ENCODED: u32 = 1;
pub const SC_MEDIA_LEDGER_EVENT_TERMINAL: u32 = 2;
pub const SC_MEDIA_LEDGER_EVENT_GENERATION_CHANGED: u32 = 3;

pub const SC_MEDIA_LEDGER_OUTCOME_ENCODED_PENDING: u32 = 1;
pub const SC_MEDIA_LEDGER_OUTCOME_ENCODED_DROPPED: u32 = 2;
pub const SC_MEDIA_LEDGER_OUTCOME_TERMINAL_RECORDED: u32 = 3;
pub const SC_MEDIA_LEDGER_OUTCOME_GENERATION_ADVANCED: u32 = 4;
pub const SC_MEDIA_LEDGER_OUTCOME_ERROR: u32 = 5;

pub const SC_MEDIA_LEDGER_ERROR_STALE_GENERATION: u32 = 1;
pub const SC_MEDIA_LEDGER_ERROR_UNKNOWN_TOKEN: u32 = 2;
pub const SC_MEDIA_LEDGER_ERROR_DUPLICATE_TERMINAL: u32 = 3;
pub const SC_MEDIA_LEDGER_ERROR_INACTIVE_GENERATION: u32 = 4;
pub const SC_MEDIA_LEDGER_ERROR_COUNTER_EXHAUSTED: u32 = 5;
pub const SC_MEDIA_LEDGER_ERROR_LEDGER_FAULTED: u32 = 6;
pub const SC_MEDIA_LEDGER_ERROR_INTERNAL_CAPACITY_INVARIANT: u32 = 7;

pub const SC_MEDIA_LEDGER_DROP_DEADLINE_MISSED: u32 = 1;
pub const SC_MEDIA_LEDGER_DROP_BACKPRESSURE: u32 = 2;
pub const SC_MEDIA_LEDGER_DROP_INVALID_ACCESS_UNIT: u32 = 3;
pub const SC_MEDIA_LEDGER_DROP_ROUTE_UNAVAILABLE: u32 = 4;
pub const SC_MEDIA_LEDGER_DROP_STALE_PRODUCER: u32 = 5;
pub const SC_MEDIA_LEDGER_DROP_SUPERSEDED: u32 = 6;
pub const SC_MEDIA_LEDGER_DROP_POLICY: u32 = 7;
pub const SC_MEDIA_LEDGER_DROP_LEDGER_CAPACITY: u32 = 8;
pub const SC_MEDIA_LEDGER_DROP_SESSION_RESET: u32 = 9;
pub const SC_MEDIA_LEDGER_DROP_RECONFIGURED: u32 = 10;
pub const SC_MEDIA_LEDGER_DROP_DISCONNECTED: u32 = 11;
pub const SC_MEDIA_LEDGER_DROP_IDENTIFIER_EXHAUSTED: u32 = 12;

pub const SC_MEDIA_LEDGER_TERMINAL_RELIABLE_SUBMITTED: u32 = 1;
pub const SC_MEDIA_LEDGER_TERMINAL_AUXILIARY_SUBMITTED: u32 = 2;
pub const SC_MEDIA_LEDGER_TERMINAL_DROPPED: u32 = 3;

pub const SC_MEDIA_LEDGER_CHANGE_SESSION_RESET: u32 = 1;
pub const SC_MEDIA_LEDGER_CHANGE_RECONFIGURED: u32 = 2;
pub const SC_MEDIA_LEDGER_CHANGE_DISCONNECTED: u32 = 3;

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScMediaLedgerConfigV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub max_pending: u32,
    pub reserved: u32,
    pub stream_generation: u64,
    pub first_token: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScMediaLedgerEventV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub event_type: u32,
    pub terminal: u32,
    pub drop_reason: u32,
    pub generation_change: u32,
    pub stream_generation: u64,
    pub token: u64,
    pub source_frame_id: u64,
    pub encoded_bytes: u64,
    pub encoded_at: u64,
    pub reserved: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScMediaLedgerOutcomeV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub outcome_type: u32,
    pub error: u32,
    pub terminal: u32,
    pub drop_reason: u32,
    pub token: u64,
    pub stream_generation: u64,
    pub previous_generation: u64,
    pub expected_generation: u64,
    pub received_generation: u64,
    pub dropped_pending: u64,
    pub reserved: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScMediaLedgerSnapshotV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub active: u32,
    pub faulted: u32,
    pub oldest_pending_present: u32,
    pub reserved: u32,
    pub stream_generation: u64,
    pub encoded: u64,
    pub reliable_submitted: u64,
    pub auxiliary_submitted: u64,
    pub dropped: u64,
    pub pending: u64,
    pub oldest_pending_encoded_at: u64,
    pub reserved_u64: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ScMediaLedgerPendingFactV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub stream_generation: u64,
    pub token: u64,
    pub source_frame_id: u64,
    pub encoded_bytes: u64,
    pub encoded_at: u64,
    pub reserved: u64,
}

/// Single-owner, serially accessed media-accounting handle.
#[repr(C)]
pub struct ScMediaLedgerV1 {
    inner: CoreMediaLedger,
}

fn drop_reason_from_ffi(value: u32) -> Option<DropReason> {
    match value {
        SC_MEDIA_LEDGER_DROP_DEADLINE_MISSED => Some(DropReason::DeadlineMissed),
        SC_MEDIA_LEDGER_DROP_BACKPRESSURE => Some(DropReason::Backpressure),
        SC_MEDIA_LEDGER_DROP_INVALID_ACCESS_UNIT => Some(DropReason::InvalidAccessUnit),
        SC_MEDIA_LEDGER_DROP_ROUTE_UNAVAILABLE => Some(DropReason::RouteUnavailable),
        SC_MEDIA_LEDGER_DROP_STALE_PRODUCER => Some(DropReason::StaleProducer),
        SC_MEDIA_LEDGER_DROP_SUPERSEDED => Some(DropReason::Superseded),
        SC_MEDIA_LEDGER_DROP_POLICY => Some(DropReason::Policy),
        SC_MEDIA_LEDGER_DROP_LEDGER_CAPACITY => Some(DropReason::LedgerCapacity),
        SC_MEDIA_LEDGER_DROP_SESSION_RESET => Some(DropReason::SessionReset),
        SC_MEDIA_LEDGER_DROP_RECONFIGURED => Some(DropReason::Reconfigured),
        SC_MEDIA_LEDGER_DROP_DISCONNECTED => Some(DropReason::Disconnected),
        SC_MEDIA_LEDGER_DROP_IDENTIFIER_EXHAUSTED => Some(DropReason::IdentifierExhausted),
        _ => None,
    }
}

fn drop_reason_to_ffi(reason: DropReason) -> u32 {
    match reason {
        DropReason::DeadlineMissed => SC_MEDIA_LEDGER_DROP_DEADLINE_MISSED,
        DropReason::Backpressure => SC_MEDIA_LEDGER_DROP_BACKPRESSURE,
        DropReason::InvalidAccessUnit => SC_MEDIA_LEDGER_DROP_INVALID_ACCESS_UNIT,
        DropReason::RouteUnavailable => SC_MEDIA_LEDGER_DROP_ROUTE_UNAVAILABLE,
        DropReason::StaleProducer => SC_MEDIA_LEDGER_DROP_STALE_PRODUCER,
        DropReason::Superseded => SC_MEDIA_LEDGER_DROP_SUPERSEDED,
        DropReason::Policy => SC_MEDIA_LEDGER_DROP_POLICY,
        DropReason::LedgerCapacity => SC_MEDIA_LEDGER_DROP_LEDGER_CAPACITY,
        DropReason::SessionReset => SC_MEDIA_LEDGER_DROP_SESSION_RESET,
        DropReason::Reconfigured => SC_MEDIA_LEDGER_DROP_RECONFIGURED,
        DropReason::Disconnected => SC_MEDIA_LEDGER_DROP_DISCONNECTED,
        DropReason::IdentifierExhausted => SC_MEDIA_LEDGER_DROP_IDENTIFIER_EXHAUSTED,
    }
}

fn terminal_from_ffi(value: u32, drop_reason: u32) -> Option<AuTerminal> {
    match value {
        SC_MEDIA_LEDGER_TERMINAL_RELIABLE_SUBMITTED if drop_reason == 0 => {
            Some(AuTerminal::ReliableSubmitted)
        }
        SC_MEDIA_LEDGER_TERMINAL_AUXILIARY_SUBMITTED if drop_reason == 0 => {
            Some(AuTerminal::AuxiliarySubmitted)
        }
        SC_MEDIA_LEDGER_TERMINAL_DROPPED => {
            drop_reason_from_ffi(drop_reason).map(AuTerminal::Dropped)
        }
        _ => None,
    }
}

fn terminal_to_ffi(terminal: AuTerminal) -> (u32, u32) {
    match terminal {
        AuTerminal::ReliableSubmitted => (SC_MEDIA_LEDGER_TERMINAL_RELIABLE_SUBMITTED, 0),
        AuTerminal::AuxiliarySubmitted => (SC_MEDIA_LEDGER_TERMINAL_AUXILIARY_SUBMITTED, 0),
        AuTerminal::Dropped(reason) => {
            (SC_MEDIA_LEDGER_TERMINAL_DROPPED, drop_reason_to_ffi(reason))
        }
    }
}

fn generation_change_from_ffi(value: u32) -> Option<GenerationChange> {
    match value {
        SC_MEDIA_LEDGER_CHANGE_SESSION_RESET => Some(GenerationChange::SessionReset),
        SC_MEDIA_LEDGER_CHANGE_RECONFIGURED => Some(GenerationChange::Reconfigured),
        SC_MEDIA_LEDGER_CHANGE_DISCONNECTED => Some(GenerationChange::Disconnected),
        _ => None,
    }
}

fn event_from_ffi(input: ScMediaLedgerEventV1) -> Option<MediaLedgerEvent> {
    if input.reserved != 0 || input.stream_generation == 0 {
        return None;
    }
    let generation = StreamGeneration::new(input.stream_generation);
    match input.event_type {
        SC_MEDIA_LEDGER_EVENT_ENCODED
            if input.terminal == 0
                && input.drop_reason == 0
                && input.generation_change == 0
                && input.token == 0
                && input.source_frame_id != 0 =>
        {
            Some(MediaLedgerEvent::Encoded(EncodedAuFact {
                stream_generation: generation,
                source_frame_id: SourceFrameId::new(input.source_frame_id),
                encoded_bytes: input.encoded_bytes,
                encoded_at: input.encoded_at,
            }))
        }
        SC_MEDIA_LEDGER_EVENT_TERMINAL
            if input.generation_change == 0
                && input.token != 0
                && input.source_frame_id == 0
                && input.encoded_bytes == 0
                && input.encoded_at == 0 =>
        {
            Some(MediaLedgerEvent::Terminal {
                generation,
                token: AuToken::new(input.token),
                terminal: terminal_from_ffi(input.terminal, input.drop_reason)?,
            })
        }
        SC_MEDIA_LEDGER_EVENT_GENERATION_CHANGED
            if input.terminal == 0
                && input.drop_reason == 0
                && input.token == 0
                && input.source_frame_id == 0
                && input.encoded_bytes == 0
                && input.encoded_at == 0 =>
        {
            Some(MediaLedgerEvent::GenerationChanged {
                generation,
                cause: generation_change_from_ffi(input.generation_change)?,
            })
        }
        _ => None,
    }
}

fn blank_outcome(struct_size: u32) -> ScMediaLedgerOutcomeV1 {
    ScMediaLedgerOutcomeV1 {
        struct_size,
        api_version: SC_API_VERSION_V1,
        outcome_type: 0,
        error: 0,
        terminal: 0,
        drop_reason: 0,
        token: 0,
        stream_generation: 0,
        previous_generation: 0,
        expected_generation: 0,
        received_generation: 0,
        dropped_pending: 0,
        reserved: 0,
    }
}

fn outcome_to_ffi(
    result: Result<MediaLedgerOutcome, MediaLedgerError>,
    struct_size: u32,
) -> ScMediaLedgerOutcomeV1 {
    let mut output = blank_outcome(struct_size);
    match result {
        Ok(MediaLedgerOutcome::EncodedPending { token }) => {
            output.outcome_type = SC_MEDIA_LEDGER_OUTCOME_ENCODED_PENDING;
            output.token = token.get();
        }
        Ok(MediaLedgerOutcome::EncodedDropped { token, reason }) => {
            output.outcome_type = SC_MEDIA_LEDGER_OUTCOME_ENCODED_DROPPED;
            output.token = token.map_or(0, AuToken::get);
            output.drop_reason = drop_reason_to_ffi(reason);
        }
        Ok(MediaLedgerOutcome::TerminalRecorded { token, terminal }) => {
            output.outcome_type = SC_MEDIA_LEDGER_OUTCOME_TERMINAL_RECORDED;
            output.token = token.get();
            (output.terminal, output.drop_reason) = terminal_to_ffi(terminal);
        }
        Ok(MediaLedgerOutcome::GenerationAdvanced {
            previous,
            current,
            dropped_pending,
            reason,
        }) => {
            output.outcome_type = SC_MEDIA_LEDGER_OUTCOME_GENERATION_ADVANCED;
            output.previous_generation = previous.get();
            output.stream_generation = current.get();
            output.dropped_pending = dropped_pending;
            output.drop_reason = drop_reason_to_ffi(reason);
        }
        Err(error) => {
            output.outcome_type = SC_MEDIA_LEDGER_OUTCOME_ERROR;
            match error {
                MediaLedgerError::StaleGeneration { expected, received } => {
                    output.error = SC_MEDIA_LEDGER_ERROR_STALE_GENERATION;
                    output.expected_generation = expected.get();
                    output.received_generation = received.get();
                }
                MediaLedgerError::UnknownToken { token } => {
                    output.error = SC_MEDIA_LEDGER_ERROR_UNKNOWN_TOKEN;
                    output.token = token.get();
                }
                MediaLedgerError::DuplicateTerminal { token } => {
                    output.error = SC_MEDIA_LEDGER_ERROR_DUPLICATE_TERMINAL;
                    output.token = token.get();
                }
                MediaLedgerError::InactiveGeneration { generation } => {
                    output.error = SC_MEDIA_LEDGER_ERROR_INACTIVE_GENERATION;
                    output.stream_generation = generation.get();
                }
                MediaLedgerError::CounterExhausted => {
                    output.error = SC_MEDIA_LEDGER_ERROR_COUNTER_EXHAUSTED;
                }
                MediaLedgerError::LedgerFaulted => {
                    output.error = SC_MEDIA_LEDGER_ERROR_LEDGER_FAULTED;
                }
                MediaLedgerError::InternalCapacityInvariant => {
                    output.error = SC_MEDIA_LEDGER_ERROR_INTERNAL_CAPACITY_INVARIANT;
                }
            }
        }
    }
    output
}
