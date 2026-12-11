use std::mem::{align_of, offset_of, size_of};
use std::ptr;

use superconnect_core::{
    sc_media_ledger_apply_v1, sc_media_ledger_dropped_for_v1, sc_media_ledger_free_v1,
    sc_media_ledger_new_v1, sc_media_ledger_pending_fact_v1, sc_media_ledger_snapshot_v1,
    ScMediaLedgerConfigV1, ScMediaLedgerEventV1, ScMediaLedgerOutcomeV1,
    ScMediaLedgerPendingFactV1, ScMediaLedgerSnapshotV1, ScMediaLedgerV1, SC_API_VERSION_V1,
    SC_INVALID_ARGUMENT, SC_MEDIA_LEDGER_CHANGE_DISCONNECTED, SC_MEDIA_LEDGER_CHANGE_SESSION_RESET,
    SC_MEDIA_LEDGER_DROP_LEDGER_CAPACITY, SC_MEDIA_LEDGER_DROP_POLICY,
    SC_MEDIA_LEDGER_DROP_SESSION_RESET, SC_MEDIA_LEDGER_ERROR_DUPLICATE_TERMINAL,
    SC_MEDIA_LEDGER_ERROR_INACTIVE_GENERATION, SC_MEDIA_LEDGER_ERROR_STALE_GENERATION,
    SC_MEDIA_LEDGER_ERROR_UNKNOWN_TOKEN, SC_MEDIA_LEDGER_EVENT_ENCODED,
    SC_MEDIA_LEDGER_EVENT_GENERATION_CHANGED, SC_MEDIA_LEDGER_EVENT_TERMINAL,
    SC_MEDIA_LEDGER_MAX_PENDING, SC_MEDIA_LEDGER_OUTCOME_ENCODED_DROPPED,
    SC_MEDIA_LEDGER_OUTCOME_ENCODED_PENDING, SC_MEDIA_LEDGER_OUTCOME_ERROR,
    SC_MEDIA_LEDGER_OUTCOME_GENERATION_ADVANCED, SC_MEDIA_LEDGER_OUTCOME_TERMINAL_RECORDED,
    SC_MEDIA_LEDGER_TERMINAL_DROPPED, SC_MEDIA_LEDGER_TERMINAL_RELIABLE_SUBMITTED, SC_NO_FRAME,
    SC_OK, SC_UNSUPPORTED_VERSION,
};

fn config() -> ScMediaLedgerConfigV1 {
    ScMediaLedgerConfigV1 {
        struct_size: size_of::<ScMediaLedgerConfigV1>() as u32,
        api_version: SC_API_VERSION_V1,
        max_pending: 2,
        reserved: 0,
        stream_generation: 10,
        first_token: 100,
    }
}

fn event(event_type: u32) -> ScMediaLedgerEventV1 {
    ScMediaLedgerEventV1 {
        struct_size: size_of::<ScMediaLedgerEventV1>() as u32,
        api_version: SC_API_VERSION_V1,
        event_type,
        terminal: 0,
        drop_reason: 0,
        generation_change: 0,
        stream_generation: 0,
        token: 0,
        source_frame_id: 0,
        encoded_bytes: 0,
        encoded_at: 0,
        reserved: 0,
    }
}

fn outcome_slot() -> ScMediaLedgerOutcomeV1 {
    ScMediaLedgerOutcomeV1 {
        struct_size: size_of::<ScMediaLedgerOutcomeV1>() as u32,
        api_version: SC_API_VERSION_V1,
        outcome_type: 0xa5a5_a5a5,
        error: 0xa5a5_a5a5,
        terminal: 0xa5a5_a5a5,
        drop_reason: 0xa5a5_a5a5,
        token: u64::MAX,
        stream_generation: u64::MAX,
        previous_generation: u64::MAX,
        expected_generation: u64::MAX,
        received_generation: u64::MAX,
        dropped_pending: u64::MAX,
        reserved: u64::MAX,
    }
}

fn snapshot_slot() -> ScMediaLedgerSnapshotV1 {
    ScMediaLedgerSnapshotV1 {
        struct_size: size_of::<ScMediaLedgerSnapshotV1>() as u32,
        api_version: SC_API_VERSION_V1,
        active: 0,
        faulted: 0,
        oldest_pending_present: 0,
        reserved: 0,
        stream_generation: 0,
        encoded: 0,
        reliable_submitted: 0,
        auxiliary_submitted: 0,
        dropped: 0,
        pending: 0,
        oldest_pending_encoded_at: 0,
        reserved_u64: 0,
    }
}

fn pending_slot() -> ScMediaLedgerPendingFactV1 {
    ScMediaLedgerPendingFactV1 {
        struct_size: size_of::<ScMediaLedgerPendingFactV1>() as u32,
        api_version: SC_API_VERSION_V1,
        stream_generation: 0,
        token: 0,
        source_frame_id: 0,
        encoded_bytes: 0,
        encoded_at: 0,
        reserved: 0,
    }
}

fn new_handle() -> *mut ScMediaLedgerV1 {
    let mut handle = ptr::null_mut();
    assert_eq!(
        unsafe { sc_media_ledger_new_v1(&config(), &mut handle) },
        SC_OK
    );
    assert!(!handle.is_null());
    handle
}

fn apply(handle: *mut ScMediaLedgerV1, event: &ScMediaLedgerEventV1) -> ScMediaLedgerOutcomeV1 {
    let mut outcome = outcome_slot();
    assert_eq!(
        unsafe { sc_media_ledger_apply_v1(handle, event, &mut outcome) },
        SC_OK
    );
    outcome
}

fn encoded(generation: u64, source_frame_id: u64, bytes: u64, at: u64) -> ScMediaLedgerEventV1 {
    let mut event = event(SC_MEDIA_LEDGER_EVENT_ENCODED);
    event.stream_generation = generation;
    event.source_frame_id = source_frame_id;
    event.encoded_bytes = bytes;
    event.encoded_at = at;
    event
}

fn terminal(generation: u64, token: u64, terminal: u32, drop_reason: u32) -> ScMediaLedgerEventV1 {
    let mut event = event(SC_MEDIA_LEDGER_EVENT_TERMINAL);
    event.stream_generation = generation;
    event.token = token;
    event.terminal = terminal;
    event.drop_reason = drop_reason;
    event
}

#[test]
fn fixed_width_layout_matches_the_c_contract() {
    assert_eq!(size_of::<ScMediaLedgerConfigV1>(), 32);
    assert_eq!(size_of::<ScMediaLedgerEventV1>(), 72);
    assert_eq!(size_of::<ScMediaLedgerOutcomeV1>(), 80);
    assert_eq!(size_of::<ScMediaLedgerSnapshotV1>(), 88);
    assert_eq!(size_of::<ScMediaLedgerPendingFactV1>(), 56);
    let expected_alignment = if cfg!(all(target_pointer_width = "32", not(target_env = "msvc"))) {
        4
    } else {
        8
    };
    assert_eq!(align_of::<ScMediaLedgerConfigV1>(), expected_alignment);
    assert_eq!(align_of::<ScMediaLedgerEventV1>(), expected_alignment);
    assert_eq!(align_of::<ScMediaLedgerOutcomeV1>(), expected_alignment);
    assert_eq!(align_of::<ScMediaLedgerSnapshotV1>(), expected_alignment);
    assert_eq!(align_of::<ScMediaLedgerPendingFactV1>(), expected_alignment);
    assert_eq!(offset_of!(ScMediaLedgerConfigV1, stream_generation), 16);
    assert_eq!(offset_of!(ScMediaLedgerEventV1, stream_generation), 24);
    assert_eq!(offset_of!(ScMediaLedgerOutcomeV1, token), 24);
    assert_eq!(offset_of!(ScMediaLedgerSnapshotV1, stream_generation), 24);
    assert_eq!(offset_of!(ScMediaLedgerPendingFactV1, token), 16);
}

#[test]
fn pull_abi_preserves_accounting_pending_facts_and_drop_counters() {
    let handle = new_handle();

    let first = apply(handle, &encoded(10, 7, 123, 1_000));
    assert_eq!(first.outcome_type, SC_MEDIA_LEDGER_OUTCOME_ENCODED_PENDING);
    assert_eq!(first.token, 100);

    let mut fact = pending_slot();
    assert_eq!(
        unsafe { sc_media_ledger_pending_fact_v1(handle, 100, &mut fact) },
        SC_OK
    );
    assert_eq!(fact.stream_generation, 10);
    assert_eq!(fact.token, 100);
    assert_eq!(fact.source_frame_id, 7);
    assert_eq!(fact.encoded_bytes, 123);
    assert_eq!(fact.encoded_at, 1_000);

    let submitted = apply(
        handle,
        &terminal(10, 100, SC_MEDIA_LEDGER_TERMINAL_RELIABLE_SUBMITTED, 0),
    );
    assert_eq!(
        submitted.outcome_type,
        SC_MEDIA_LEDGER_OUTCOME_TERMINAL_RECORDED
    );
    assert_eq!(submitted.token, 100);
    assert_eq!(
        submitted.terminal,
        SC_MEDIA_LEDGER_TERMINAL_RELIABLE_SUBMITTED
    );

    assert_eq!(apply(handle, &encoded(10, 8, 10, 2_000)).token, 101);
    assert_eq!(apply(handle, &encoded(10, 9, 11, 3_000)).token, 102);
    let capacity_drop = apply(handle, &encoded(10, 10, 12, 4_000));
    assert_eq!(
        capacity_drop.outcome_type,
        SC_MEDIA_LEDGER_OUTCOME_ENCODED_DROPPED
    );
    assert_eq!(capacity_drop.token, 103);
    assert_eq!(
        capacity_drop.drop_reason,
        SC_MEDIA_LEDGER_DROP_LEDGER_CAPACITY
    );

    let mut reset = event(SC_MEDIA_LEDGER_EVENT_GENERATION_CHANGED);
    reset.stream_generation = 11;
    reset.generation_change = SC_MEDIA_LEDGER_CHANGE_SESSION_RESET;
    let advanced = apply(handle, &reset);
    assert_eq!(
        advanced.outcome_type,
        SC_MEDIA_LEDGER_OUTCOME_GENERATION_ADVANCED
    );
    assert_eq!(advanced.previous_generation, 10);
    assert_eq!(advanced.stream_generation, 11);
    assert_eq!(advanced.dropped_pending, 2);
    assert_eq!(advanced.drop_reason, SC_MEDIA_LEDGER_DROP_SESSION_RESET);

    let mut snapshot = snapshot_slot();
    assert_eq!(
        unsafe { sc_media_ledger_snapshot_v1(handle, &mut snapshot) },
        SC_OK
    );
    assert_eq!(snapshot.stream_generation, 11);
    assert_eq!(snapshot.active, 1);
    assert_eq!(snapshot.encoded, 4);
    assert_eq!(snapshot.reliable_submitted, 1);
    assert_eq!(snapshot.dropped, 3);
    assert_eq!(snapshot.pending, 0);
    assert_eq!(snapshot.oldest_pending_present, 0);

    let mut count = 0_u64;
    assert_eq!(
        unsafe {
            sc_media_ledger_dropped_for_v1(handle, SC_MEDIA_LEDGER_DROP_LEDGER_CAPACITY, &mut count)
        },
        SC_OK
    );
    assert_eq!(count, 1);
    assert_eq!(
        unsafe {
            sc_media_ledger_dropped_for_v1(handle, SC_MEDIA_LEDGER_DROP_SESSION_RESET, &mut count)
        },
        SC_OK
    );
    assert_eq!(count, 2);

    let unchanged = fact;
    assert_eq!(
        unsafe { sc_media_ledger_pending_fact_v1(handle, 101, &mut fact) },
        SC_NO_FRAME
    );
    assert_eq!(fact, unchanged);
    assert_eq!(unsafe { sc_media_ledger_free_v1(handle) }, SC_OK);
}

#[test]
fn every_safe_reducer_error_is_an_explicit_atomic_outcome() {
    let handle = new_handle();

    let unknown = apply(
        handle,
        &terminal(10, 99, SC_MEDIA_LEDGER_TERMINAL_RELIABLE_SUBMITTED, 0),
    );
    assert_eq!(unknown.outcome_type, SC_MEDIA_LEDGER_OUTCOME_ERROR);
    assert_eq!(unknown.error, SC_MEDIA_LEDGER_ERROR_UNKNOWN_TOKEN);
    assert_eq!(unknown.token, 99);

    let stale = apply(handle, &encoded(12, 1, 1, 1));
    assert_eq!(stale.outcome_type, SC_MEDIA_LEDGER_OUTCOME_ERROR);
    assert_eq!(stale.error, SC_MEDIA_LEDGER_ERROR_STALE_GENERATION);
    assert_eq!(stale.expected_generation, 10);
    assert_eq!(stale.received_generation, 12);

    assert_eq!(apply(handle, &encoded(10, 2, 1, 1)).token, 100);
    assert_eq!(
        apply(
            handle,
            &terminal(
                10,
                100,
                SC_MEDIA_LEDGER_TERMINAL_DROPPED,
                SC_MEDIA_LEDGER_DROP_POLICY
            ),
        )
        .outcome_type,
        SC_MEDIA_LEDGER_OUTCOME_TERMINAL_RECORDED
    );
    let duplicate = apply(
        handle,
        &terminal(10, 100, SC_MEDIA_LEDGER_TERMINAL_RELIABLE_SUBMITTED, 0),
    );
    assert_eq!(duplicate.outcome_type, SC_MEDIA_LEDGER_OUTCOME_ERROR);
    assert_eq!(duplicate.error, SC_MEDIA_LEDGER_ERROR_DUPLICATE_TERMINAL);
    assert_eq!(duplicate.token, 100);

    let mut disconnected = event(SC_MEDIA_LEDGER_EVENT_GENERATION_CHANGED);
    disconnected.stream_generation = 11;
    disconnected.generation_change = SC_MEDIA_LEDGER_CHANGE_DISCONNECTED;
    assert_eq!(
        apply(handle, &disconnected).outcome_type,
        SC_MEDIA_LEDGER_OUTCOME_GENERATION_ADVANCED
    );
    let inactive = apply(handle, &encoded(11, 3, 1, 1));
    assert_eq!(inactive.outcome_type, SC_MEDIA_LEDGER_OUTCOME_ERROR);
    assert_eq!(inactive.error, SC_MEDIA_LEDGER_ERROR_INACTIVE_GENERATION);
    assert_eq!(inactive.stream_generation, 11);
    assert_eq!(unsafe { sc_media_ledger_free_v1(handle) }, SC_OK);
}

#[test]
fn invalid_config_ids_enums_and_reserved_fields_leave_outputs_unchanged() {
    let mut handle = ptr::null_mut();
    for invalid in [
        ScMediaLedgerConfigV1 {
            stream_generation: 0,
            ..config()
        },
        ScMediaLedgerConfigV1 {
            first_token: 0,
            ..config()
        },
        ScMediaLedgerConfigV1 {
            max_pending: 0,
            ..config()
        },
        ScMediaLedgerConfigV1 {
            max_pending: SC_MEDIA_LEDGER_MAX_PENDING + 1,
            ..config()
        },
        ScMediaLedgerConfigV1 {
            reserved: 1,
            ..config()
        },
    ] {
        assert_eq!(
            unsafe { sc_media_ledger_new_v1(&invalid, &mut handle) },
            SC_INVALID_ARGUMENT
        );
        assert!(handle.is_null());
    }

    let ledger = new_handle();
    let mut output = outcome_slot();
    let sentinel = output;
    let invalid_events = [
        encoded(0, 1, 1, 1),
        encoded(10, 0, 1, 1),
        terminal(10, 0, SC_MEDIA_LEDGER_TERMINAL_RELIABLE_SUBMITTED, 0),
        terminal(10, 1, 99, 0),
        terminal(10, 1, SC_MEDIA_LEDGER_TERMINAL_DROPPED, 99),
        {
            let mut value = event(SC_MEDIA_LEDGER_EVENT_GENERATION_CHANGED);
            value.stream_generation = 11;
            value.generation_change = 99;
            value
        },
        {
            let mut value = encoded(10, 1, 1, 1);
            value.reserved = 1;
            value
        },
    ];
    for invalid in invalid_events {
        assert_eq!(
            unsafe { sc_media_ledger_apply_v1(ledger, &invalid, &mut output) },
            SC_INVALID_ARGUMENT
        );
        assert_eq!(output, sentinel);
    }
    assert_eq!(unsafe { sc_media_ledger_free_v1(ledger) }, SC_OK);
}

#[repr(C, align(8))]
struct VersionPrefix {
    struct_size: u32,
    api_version: u32,
}

#[test]
fn null_misaligned_aliased_and_versioned_pointers_fail_closed() {
    let mut handle = ptr::null_mut();
    assert_eq!(
        unsafe { sc_media_ledger_new_v1(ptr::null(), &mut handle) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_media_ledger_new_v1(&config(), ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );
    let mut wrong = config();
    wrong.api_version = 99;
    assert_eq!(
        unsafe { sc_media_ledger_new_v1(&wrong, &mut handle) },
        SC_UNSUPPORTED_VERSION
    );
    let mut aliased_config = config();
    assert_eq!(
        unsafe {
            sc_media_ledger_new_v1(
                &aliased_config,
                (&mut aliased_config as *mut ScMediaLedgerConfigV1).cast::<*mut ScMediaLedgerV1>(),
            )
        },
        SC_INVALID_ARGUMENT
    );

    let ledger = new_handle();
    let mut output = outcome_slot();
    let sentinel = output;
    assert_eq!(
        unsafe { sc_media_ledger_apply_v1(ptr::null_mut(), &encoded(10, 1, 1, 1), &mut output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_media_ledger_apply_v1(ledger, ptr::null(), &mut output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_media_ledger_apply_v1(ledger, &encoded(10, 1, 1, 1), ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );

    let mut short_event = VersionPrefix {
        struct_size: size_of::<VersionPrefix>() as u32,
        api_version: SC_API_VERSION_V1,
    };
    assert_eq!(
        unsafe {
            sc_media_ledger_apply_v1(
                ledger,
                (&mut short_event as *mut VersionPrefix).cast::<ScMediaLedgerEventV1>(),
                &mut output,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(output, sentinel);
    output.api_version = 99;
    assert_eq!(
        unsafe { sc_media_ledger_apply_v1(ledger, &encoded(10, 1, 1, 1), &mut output) },
        SC_UNSUPPORTED_VERSION
    );
    assert_eq!(output.api_version, 99);
    output = sentinel;

    let event = encoded(10, 1, 1, 1);
    assert_eq!(
        unsafe {
            sc_media_ledger_apply_v1(
                ledger,
                &event,
                (&event as *const ScMediaLedgerEventV1)
                    .cast_mut()
                    .cast::<ScMediaLedgerOutcomeV1>(),
            )
        },
        SC_INVALID_ARGUMENT
    );

    let bytes = [0_u8; size_of::<ScMediaLedgerEventV1>() + 1];
    let misaligned = unsafe { bytes.as_ptr().add(1).cast::<ScMediaLedgerEventV1>() };
    assert_eq!(
        unsafe { sc_media_ledger_apply_v1(ledger, misaligned, &mut output) },
        SC_INVALID_ARGUMENT
    );
    let misaligned_handle = unsafe { ledger.cast::<u8>().add(1).cast::<ScMediaLedgerV1>() };
    let mut snapshot = snapshot_slot();
    assert_eq!(
        unsafe { sc_media_ledger_snapshot_v1(misaligned_handle, &mut snapshot) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_media_ledger_free_v1(misaligned_handle) },
        SC_INVALID_ARGUMENT
    );

    let mut short = VersionPrefix {
        struct_size: size_of::<VersionPrefix>() as u32,
        api_version: SC_API_VERSION_V1,
    };
    assert_eq!(
        unsafe {
            sc_media_ledger_snapshot_v1(
                ledger,
                (&mut short as *mut VersionPrefix).cast::<ScMediaLedgerSnapshotV1>(),
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_media_ledger_snapshot_v1(ledger, ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_media_ledger_pending_fact_v1(ledger, 0, &mut pending_slot()) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_media_ledger_pending_fact_v1(ledger, 1, ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );
    let mut count = 0_u64;
    assert_eq!(
        unsafe { sc_media_ledger_dropped_for_v1(ledger, 99, &mut count) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_media_ledger_dropped_for_v1(ledger, SC_MEDIA_LEDGER_DROP_POLICY, ptr::null_mut())
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_media_ledger_dropped_for_v1(
                ledger,
                SC_MEDIA_LEDGER_DROP_POLICY,
                ledger.cast::<u64>(),
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(unsafe { sc_media_ledger_free_v1(ledger) }, SC_OK);
    assert_eq!(unsafe { sc_media_ledger_free_v1(ptr::null_mut()) }, SC_OK);
}

#[repr(C)]
struct ExtendedOutcome {
    known: ScMediaLedgerOutcomeV1,
    future: [u64; 2],
}

#[test]
fn oversized_output_prefix_preserves_unknown_future_bytes() {
    let ledger = new_handle();
    let mut output = ExtendedOutcome {
        known: ScMediaLedgerOutcomeV1 {
            struct_size: size_of::<ExtendedOutcome>() as u32,
            ..outcome_slot()
        },
        future: [0x1122_3344_5566_7788, 0x99aa_bbcc_ddee_ff00],
    };

    assert_eq!(
        unsafe { sc_media_ledger_apply_v1(ledger, &encoded(10, 1, 1, 1), &mut output.known) },
        SC_OK
    );
    assert_eq!(
        output.known.struct_size,
        size_of::<ExtendedOutcome>() as u32
    );
    assert_eq!(
        output.known.outcome_type,
        SC_MEDIA_LEDGER_OUTCOME_ENCODED_PENDING
    );
    assert_eq!(
        output.future,
        [0x1122_3344_5566_7788, 0x99aa_bbcc_ddee_ff00]
    );
    assert_eq!(unsafe { sc_media_ledger_free_v1(ledger) }, SC_OK);
}
