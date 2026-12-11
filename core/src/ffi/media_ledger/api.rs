use std::mem::size_of;
use std::ptr;

use crate::media_ledger::{
    AuToken, MediaLedgerConfig, ScMediaLedger as CoreMediaLedger, StreamGeneration,
};

use super::super::{
    byte_ranges_are_disjoint, checked_byte_range, ffi_guard, pointer_is_aligned,
    versioned_pointer_status, ScStatus, SC_API_VERSION_V1, SC_INTERNAL_ERROR, SC_INVALID_ARGUMENT,
    SC_NO_FRAME, SC_OK,
};
use super::{
    drop_reason_from_ffi, event_from_ffi, outcome_to_ffi, ScMediaLedgerConfigV1,
    ScMediaLedgerEventV1, ScMediaLedgerOutcomeV1, ScMediaLedgerPendingFactV1,
    ScMediaLedgerSnapshotV1, ScMediaLedgerV1, SC_MEDIA_LEDGER_MAX_PENDING,
};

fn handle_range(handle: *const ScMediaLedgerV1) -> Option<(usize, usize)> {
    checked_byte_range(handle.cast::<u8>(), size_of::<ScMediaLedgerV1>())
}

#[no_mangle]
pub unsafe extern "C" fn sc_media_ledger_new_v1(
    config: *const ScMediaLedgerConfigV1,
    output: *mut *mut ScMediaLedgerV1,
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
            checked_byte_range(config.cast::<u8>(), size_of::<ScMediaLedgerConfigV1>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(output_range) =
            checked_byte_range(output.cast::<u8>(), size_of::<*mut ScMediaLedgerV1>())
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
            || config.first_token == 0
            || config.max_pending == 0
            || config.max_pending > SC_MEDIA_LEDGER_MAX_PENDING
        {
            return SC_INVALID_ARGUMENT;
        }
        let Ok(safe_config) = MediaLedgerConfig::new(config.max_pending as usize) else {
            return SC_INVALID_ARGUMENT;
        };
        let Ok(inner) = CoreMediaLedger::with_token_seed(
            safe_config,
            StreamGeneration::new(config.stream_generation),
            config.first_token,
        ) else {
            return SC_INVALID_ARGUMENT;
        };
        output.write(Box::into_raw(Box::new(ScMediaLedgerV1 { inner })));
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_media_ledger_free_v1(ledger: *mut ScMediaLedgerV1) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if ledger.is_null() {
            return SC_OK;
        }
        if !pointer_is_aligned(ledger) {
            return SC_INVALID_ARGUMENT;
        }
        drop(Box::from_raw(ledger));
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_media_ledger_apply_v1(
    ledger: *mut ScMediaLedgerV1,
    event: *const ScMediaLedgerEventV1,
    output: *mut ScMediaLedgerOutcomeV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if ledger.is_null() || !pointer_is_aligned(ledger) {
            return SC_INVALID_ARGUMENT;
        }
        let event_status = versioned_pointer_status(event);
        if event_status != SC_OK {
            return event_status;
        }
        let output_status = versioned_pointer_status(output);
        if output_status != SC_OK {
            return output_status;
        }
        let Some(ledger_range) = handle_range(ledger) else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(event_range) =
            checked_byte_range(event.cast::<u8>(), size_of::<ScMediaLedgerEventV1>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(output_range) =
            checked_byte_range(output.cast::<u8>(), size_of::<ScMediaLedgerOutcomeV1>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[ledger_range, event_range, output_range]) {
            return SC_INVALID_ARGUMENT;
        }
        let Some(event) = event_from_ffi(event.read()) else {
            return SC_INVALID_ARGUMENT;
        };
        let struct_size = output.cast::<u32>().read_unaligned();
        let result = (&mut *ledger).inner.apply(event);
        let outcome = outcome_to_ffi(result, struct_size);
        output.write(outcome);
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_media_ledger_snapshot_v1(
    ledger: *const ScMediaLedgerV1,
    output: *mut ScMediaLedgerSnapshotV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if ledger.is_null() || !pointer_is_aligned(ledger) {
            return SC_INVALID_ARGUMENT;
        }
        let status = versioned_pointer_status(output);
        if status != SC_OK {
            return status;
        }
        let Some(ledger_range) = handle_range(ledger) else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(output_range) =
            checked_byte_range(output.cast::<u8>(), size_of::<ScMediaLedgerSnapshotV1>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[ledger_range, output_range]) {
            return SC_INVALID_ARGUMENT;
        }
        let struct_size = output.cast::<u32>().read_unaligned();
        let snapshot = (&*ledger).inner.snapshot();
        output.write(ScMediaLedgerSnapshotV1 {
            struct_size,
            api_version: SC_API_VERSION_V1,
            active: u32::from(snapshot.active),
            faulted: u32::from(snapshot.faulted),
            oldest_pending_present: u32::from(snapshot.oldest_pending_encoded_at.is_some()),
            reserved: 0,
            stream_generation: snapshot.stream_generation.get(),
            encoded: snapshot.encoded,
            reliable_submitted: snapshot.reliable_submitted,
            auxiliary_submitted: snapshot.auxiliary_submitted,
            dropped: snapshot.dropped,
            pending: snapshot.pending,
            oldest_pending_encoded_at: snapshot.oldest_pending_encoded_at.unwrap_or(0),
            reserved_u64: 0,
        });
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_media_ledger_pending_fact_v1(
    ledger: *const ScMediaLedgerV1,
    token: u64,
    output: *mut ScMediaLedgerPendingFactV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if ledger.is_null() || !pointer_is_aligned(ledger) || token == 0 {
            return SC_INVALID_ARGUMENT;
        }
        let status = versioned_pointer_status(output);
        if status != SC_OK {
            return status;
        }
        let Some(ledger_range) = handle_range(ledger) else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(output_range) =
            checked_byte_range(output.cast::<u8>(), size_of::<ScMediaLedgerPendingFactV1>())
        else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[ledger_range, output_range]) {
            return SC_INVALID_ARGUMENT;
        }
        let Some(fact) = (&*ledger).inner.pending_fact(AuToken::new(token)) else {
            return SC_NO_FRAME;
        };
        let struct_size = output.cast::<u32>().read_unaligned();
        output.write(ScMediaLedgerPendingFactV1 {
            struct_size,
            api_version: SC_API_VERSION_V1,
            stream_generation: fact.stream_generation.get(),
            token,
            source_frame_id: fact.source_frame_id.get(),
            encoded_bytes: fact.encoded_bytes,
            encoded_at: fact.encoded_at,
            reserved: 0,
        });
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_media_ledger_dropped_for_v1(
    ledger: *const ScMediaLedgerV1,
    reason: u32,
    output: *mut u64,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if ledger.is_null()
            || !pointer_is_aligned(ledger)
            || output.is_null()
            || !pointer_is_aligned(output)
        {
            return SC_INVALID_ARGUMENT;
        }
        let Some(reason) = drop_reason_from_ffi(reason) else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(ledger_range) = handle_range(ledger) else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(output_range) = checked_byte_range(output.cast::<u8>(), size_of::<u64>()) else {
            return SC_INVALID_ARGUMENT;
        };
        if !byte_ranges_are_disjoint(&[ledger_range, output_range]) {
            return SC_INVALID_ARGUMENT;
        }
        let count = (&*ledger).inner.dropped_for(reason);
        output.write(count);
        SC_OK
    })
}
