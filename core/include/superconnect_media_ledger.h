#pragma once

#include "superconnect_ffi_types.h"

#ifdef __cplusplus
extern "C" {
#endif

enum {
    SC_MEDIA_LEDGER_MAX_PENDING = 256,
};

enum {
    SC_MEDIA_LEDGER_EVENT_ENCODED = 1,
    SC_MEDIA_LEDGER_EVENT_TERMINAL = 2,
    SC_MEDIA_LEDGER_EVENT_GENERATION_CHANGED = 3,
};

enum {
    SC_MEDIA_LEDGER_OUTCOME_ENCODED_PENDING = 1,
    SC_MEDIA_LEDGER_OUTCOME_ENCODED_DROPPED = 2,
    SC_MEDIA_LEDGER_OUTCOME_TERMINAL_RECORDED = 3,
    SC_MEDIA_LEDGER_OUTCOME_GENERATION_ADVANCED = 4,
    SC_MEDIA_LEDGER_OUTCOME_ERROR = 5,
};

enum {
    SC_MEDIA_LEDGER_ERROR_STALE_GENERATION = 1,
    SC_MEDIA_LEDGER_ERROR_UNKNOWN_TOKEN = 2,
    SC_MEDIA_LEDGER_ERROR_DUPLICATE_TERMINAL = 3,
    SC_MEDIA_LEDGER_ERROR_INACTIVE_GENERATION = 4,
    SC_MEDIA_LEDGER_ERROR_COUNTER_EXHAUSTED = 5,
    SC_MEDIA_LEDGER_ERROR_LEDGER_FAULTED = 6,
    SC_MEDIA_LEDGER_ERROR_INTERNAL_CAPACITY_INVARIANT = 7,
};

enum {
    SC_MEDIA_LEDGER_DROP_DEADLINE_MISSED = 1,
    SC_MEDIA_LEDGER_DROP_BACKPRESSURE = 2,
    SC_MEDIA_LEDGER_DROP_INVALID_ACCESS_UNIT = 3,
    SC_MEDIA_LEDGER_DROP_ROUTE_UNAVAILABLE = 4,
    SC_MEDIA_LEDGER_DROP_STALE_PRODUCER = 5,
    SC_MEDIA_LEDGER_DROP_SUPERSEDED = 6,
    SC_MEDIA_LEDGER_DROP_POLICY = 7,
    SC_MEDIA_LEDGER_DROP_LEDGER_CAPACITY = 8,
    SC_MEDIA_LEDGER_DROP_SESSION_RESET = 9,
    SC_MEDIA_LEDGER_DROP_RECONFIGURED = 10,
    SC_MEDIA_LEDGER_DROP_DISCONNECTED = 11,
    SC_MEDIA_LEDGER_DROP_IDENTIFIER_EXHAUSTED = 12,
};

enum {
    SC_MEDIA_LEDGER_TERMINAL_RELIABLE_SUBMITTED = 1,
    SC_MEDIA_LEDGER_TERMINAL_AUXILIARY_SUBMITTED = 2,
    SC_MEDIA_LEDGER_TERMINAL_DROPPED = 3,
};

enum {
    SC_MEDIA_LEDGER_CHANGE_SESSION_RESET = 1,
    SC_MEDIA_LEDGER_CHANGE_RECONFIGURED = 2,
    SC_MEDIA_LEDGER_CHANGE_DISCONNECTED = 3,
};

/* Stable 32-byte layout on supported 32-bit and 64-bit C ABIs. */
typedef struct ScMediaLedgerConfigV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t max_pending;
    uint32_t reserved;
    uint64_t stream_generation;
    uint64_t first_token;
} ScMediaLedgerConfigV1;

/*
 * Stable 72-byte layout. Fields not selected by type must be zero. Every
 * selected generation, token, and source_frame_id must be nonzero.
 */
typedef struct ScMediaLedgerEventV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t type;
    uint32_t terminal;
    uint32_t drop_reason;
    uint32_t generation_change;
    uint64_t stream_generation;
    uint64_t token;
    uint64_t source_frame_id;
    uint64_t encoded_bytes;
    uint64_t encoded_at;
    uint64_t reserved;
} ScMediaLedgerEventV1;

/* Stable 80-byte layout. An apply failure never partially writes this value. */
typedef struct ScMediaLedgerOutcomeV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t type;
    uint32_t error;
    uint32_t terminal;
    uint32_t drop_reason;
    uint64_t token;
    uint64_t stream_generation;
    uint64_t previous_generation;
    uint64_t expected_generation;
    uint64_t received_generation;
    uint64_t dropped_pending;
    uint64_t reserved;
} ScMediaLedgerOutcomeV1;

/* Stable 88-byte layout on supported 32-bit and 64-bit C ABIs. */
typedef struct ScMediaLedgerSnapshotV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t active;
    uint32_t faulted;
    uint32_t oldest_pending_present;
    uint32_t reserved;
    uint64_t stream_generation;
    uint64_t encoded;
    uint64_t reliable_submitted;
    uint64_t auxiliary_submitted;
    uint64_t dropped;
    uint64_t pending;
    uint64_t oldest_pending_encoded_at;
    uint64_t reserved_u64;
} ScMediaLedgerSnapshotV1;

/* Stable 56-byte layout on supported 32-bit and 64-bit C ABIs. */
typedef struct ScMediaLedgerPendingFactV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint64_t stream_generation;
    uint64_t token;
    uint64_t source_frame_id;
    uint64_t encoded_bytes;
    uint64_t encoded_at;
    uint64_t reserved;
} ScMediaLedgerPendingFactV1;

typedef struct ScMediaLedgerV1 ScMediaLedgerV1;

/*
 * The opaque handle has exactly one owner and must be accessed serially. Core
 * retains no caller pointer, payload, callback, thread, or platform object.
 * Safe reducer errors are returned as SC_OK plus OUTCOME_ERROR; malformed ABI
 * inputs return ScStatus and leave caller-owned outputs unchanged.
 */
ScStatus sc_media_ledger_new_v1(
    const ScMediaLedgerConfigV1* config,
    ScMediaLedgerV1** output
);
ScStatus sc_media_ledger_free_v1(ScMediaLedgerV1* ledger);
ScStatus sc_media_ledger_apply_v1(
    ScMediaLedgerV1* ledger,
    const ScMediaLedgerEventV1* event,
    ScMediaLedgerOutcomeV1* output
);
ScStatus sc_media_ledger_snapshot_v1(
    const ScMediaLedgerV1* ledger,
    ScMediaLedgerSnapshotV1* output
);
ScStatus sc_media_ledger_pending_fact_v1(
    const ScMediaLedgerV1* ledger,
    uint64_t token,
    ScMediaLedgerPendingFactV1* output
);
ScStatus sc_media_ledger_dropped_for_v1(
    const ScMediaLedgerV1* ledger,
    uint32_t reason,
    uint64_t* output
);

#ifdef __cplusplus
}
#endif
