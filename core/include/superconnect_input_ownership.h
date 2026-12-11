#pragma once

#include <stddef.h>

#include "superconnect_ffi_types.h"

#ifdef __cplusplus
extern "C" {
#endif

enum {
    SC_INPUT_OWNERSHIP_MAX_EFFECTS = 4,
};

enum {
    SC_INPUT_OWNERSHIP_EVENT_BEGIN = 1,
    SC_INPUT_OWNERSHIP_EVENT_DRIVER_READY = 2,
    SC_INPUT_OWNERSHIP_EVENT_DRIVER_FAILED = 3,
    SC_INPUT_OWNERSHIP_EVENT_INPUT = 4,
    SC_INPUT_OWNERSHIP_EVENT_ESCAPE_GESTURE = 5,
    SC_INPUT_OWNERSHIP_EVENT_RELEASE_REQUESTED = 6,
    SC_INPUT_OWNERSHIP_EVENT_CONNECTION_LOST = 7,
    SC_INPUT_OWNERSHIP_EVENT_DRIVER_RELEASED = 8,
    SC_INPUT_OWNERSHIP_EVENT_RESET_SEND_SETTLED = 9,
};

enum {
    SC_INPUT_OWNERSHIP_EFFECT_INSTALL_DRIVER = 1,
    SC_INPUT_OWNERSHIP_EFFECT_FORWARD_INPUT = 2,
    SC_INPUT_OWNERSHIP_EFFECT_SEND_REMOTE_RESET = 3,
    SC_INPUT_OWNERSHIP_EFFECT_RELEASE_DRIVER = 4,
    SC_INPUT_OWNERSHIP_EFFECT_OWNERSHIP_CHANGED = 5,
    SC_INPUT_OWNERSHIP_EFFECT_FATAL = 6,
};

enum {
    SC_INPUT_OWNERSHIP_KIND_KEY = 1,
    SC_INPUT_OWNERSHIP_KIND_POINTER = 2,
};

enum {
    SC_INPUT_OWNERSHIP_RESET_SENT = 1,
    SC_INPUT_OWNERSHIP_RESET_TRANSPORT_UNAVAILABLE = 2,
};

enum {
    SC_INPUT_OWNERSHIP_STATE_LOCAL = 0,
    SC_INPUT_OWNERSHIP_STATE_ARMING = 1,
    SC_INPUT_OWNERSHIP_STATE_REMOTE = 2,
    SC_INPUT_OWNERSHIP_STATE_RELEASING = 3,
};

enum {
    SC_INPUT_OWNERSHIP_FATAL_DRIVER_FAILED = 1,
    SC_INPUT_OWNERSHIP_FATAL_ACTION_ID_EXHAUSTED = 2,
    SC_INPUT_OWNERSHIP_FATAL_INPUT_SEQUENCE_EXHAUSTED = 3,
};

enum {
    SC_INPUT_RESET_REASON_MAX_BYTES_V1 = 64,
};

typedef struct ScInputOwnershipConfigV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint64_t first_action_id;
    uint64_t reserved;
} ScInputOwnershipConfigV1;

/*
 * value carries InputKind only for INPUT and ResetSendOutcome only for
 * RESET_SEND_SETTLED. Every identifier not selected by type must be zero.
 * generation and every selected identifier are nonzero. Escape is a semantic
 * event: no platform key code crosses this boundary.
 */
typedef struct ScInputOwnershipEventV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t type;
    uint32_t value;
    uint64_t generation;
    uint64_t sequence;
    uint64_t driver_operation_id;
    uint64_t remote_reset_id;
    uint64_t reserved;
} ScInputOwnershipEventV1;

typedef struct ScInputOwnershipEffectV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t type;
    uint32_t value;
    uint64_t generation;
    uint64_t sequence;
    uint64_t driver_operation_id;
    uint64_t remote_reset_id;
    uint64_t reserved;
} ScInputOwnershipEffectV1;

typedef struct ScInputOwnershipSnapshotV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t state;
    uint32_t reserved;
    uint64_t active_generation;
} ScInputOwnershipSnapshotV1;

/* Stable 88-byte canonical input_reset CONTROL record. */
typedef struct ScInputResetWireV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t reason_size;
    uint32_t reserved;
    uint8_t reason[SC_INPUT_RESET_REASON_MAX_BYTES_V1];
    uint64_t reserved_u64;
} ScInputResetWireV1;

typedef struct ScInputOwnershipV1 ScInputOwnershipV1;

/*
 * A handle has one owner and must be called serially. Core retains no caller
 * pointer and invokes no callback. apply writes at most
 * SC_INPUT_OWNERSHIP_MAX_EFFECTS effects into caller-owned storage. Capacity
 * below that fixed bound returns SC_BUFFER_TOO_SMALL, reports the bound in
 * effect_count, and leaves reducer state unchanged.
 */
ScStatus sc_input_ownership_new_v1(
    const ScInputOwnershipConfigV1* config,
    ScInputOwnershipV1** output
);
ScStatus sc_input_ownership_free_v1(ScInputOwnershipV1* ownership);
ScStatus sc_input_ownership_apply_v1(
    ScInputOwnershipV1* ownership,
    const ScInputOwnershipEventV1* event,
    ScInputOwnershipEffectV1* effects,
    uint32_t effect_capacity,
    uint32_t* effect_count
);
ScStatus sc_input_ownership_snapshot_v1(
    const ScInputOwnershipV1* ownership,
    ScInputOwnershipSnapshotV1* output
);
/* Two-call caller-owned encode and atomic strict decode. */
ScStatus sc_input_reset_wire_encode_v1(
    const ScInputResetWireV1* value,
    uint8_t* output,
    size_t output_capacity,
    size_t* needed
);
ScStatus sc_input_reset_wire_decode_v1(
    const uint8_t* input,
    size_t input_length,
    ScInputResetWireV1* output
);

#ifdef __cplusplus
}
#endif
