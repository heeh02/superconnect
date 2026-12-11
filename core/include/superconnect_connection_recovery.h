#pragma once

#include "superconnect_ffi_types.h"

#ifdef __cplusplus
extern "C" {
#endif

enum {
    SC_CONNECTION_MAX_BACKOFF_STEPS = 8,
    SC_CONNECTION_MAX_EFFECTS = 8,
};

enum {
    SC_CONNECTION_EVENT_START = 1,
    SC_CONNECTION_EVENT_PATH_CHANGED = 2,
    SC_CONNECTION_EVENT_ENDPOINT_OBSERVED = 3,
    SC_CONNECTION_EVENT_DISCOVERY_UNAVAILABLE = 4,
    SC_CONNECTION_EVENT_DIAL_STARTED = 5,
    SC_CONNECTION_EVENT_DIAL_FAILED = 6,
    SC_CONNECTION_EVENT_DIAL_SUCCEEDED = 7,
    SC_CONNECTION_EVENT_TIMER_FIRED = 8,
    SC_CONNECTION_EVENT_HEARTBEAT_EXPIRED = 9,
    SC_CONNECTION_EVENT_CONNECTION_LOST = 10,
    SC_CONNECTION_EVENT_USER_DISCONNECTED = 11,
};

enum {
    SC_CONNECTION_EFFECT_REFRESH_DISCOVERY = 1,
    SC_CONNECTION_EFFECT_WAIT_FOR_PATH = 2,
    SC_CONNECTION_EFFECT_DIAL = 3,
    SC_CONNECTION_EFFECT_CANCEL_ATTEMPT = 4,
    SC_CONNECTION_EFFECT_ARM_TIMER = 5,
    SC_CONNECTION_EFFECT_CANCEL_TIMER = 6,
    SC_CONNECTION_EFFECT_CLOSE_SESSION = 7,
    SC_CONNECTION_EFFECT_NOTIFY_RECOVERING = 8,
    SC_CONNECTION_EFFECT_NOTIFY_CONNECTED = 9,
    SC_CONNECTION_EFFECT_NOTIFY_TERMINAL = 10,
};

enum {
    SC_CONNECTION_PATH_UNKNOWN = 0,
    SC_CONNECTION_PATH_UNAVAILABLE = 1,
    SC_CONNECTION_PATH_AVAILABLE_PREFERRED_ONLY = 2,
    SC_CONNECTION_PATH_AVAILABLE_WITH_DEFAULT = 3,
};

enum {
    SC_CONNECTION_ROUTE_PREFERRED = 1,
    SC_CONNECTION_ROUTE_DEFAULT = 2,
};

enum {
    SC_CONNECTION_FAILURE_NETWORK_DOWN = 1,
    SC_CONNECTION_FAILURE_NETWORK_UNREACHABLE = 2,
    SC_CONNECTION_FAILURE_PATH_LOST = 3,
    SC_CONNECTION_FAILURE_ADDRESS_CHANGED = 4,
    SC_CONNECTION_FAILURE_TIMEOUT = 5,
    SC_CONNECTION_FAILURE_AUTHENTICATION_REJECTED = 6,
    SC_CONNECTION_FAILURE_PROTOCOL_INCOMPATIBLE = 7,
    SC_CONNECTION_FAILURE_USER_CANCELLED = 8,
};

enum {
    SC_CONNECTION_REASON_INITIAL_CONNECT = 1,
    SC_CONNECTION_REASON_PATH_UNAVAILABLE = 2,
    SC_CONNECTION_REASON_PATH_RESTORED = 3,
    SC_CONNECTION_REASON_NETWORK_DOWN = 4,
    SC_CONNECTION_REASON_NETWORK_UNREACHABLE = 5,
    SC_CONNECTION_REASON_PATH_LOST = 6,
    SC_CONNECTION_REASON_ADDRESS_CHANGED = 7,
    SC_CONNECTION_REASON_TIMEOUT = 8,
    SC_CONNECTION_REASON_HEARTBEAT_EXPIRED = 9,
};

enum {
    SC_CONNECTION_TERMINAL_AUTHENTICATION_REJECTED = 1,
    SC_CONNECTION_TERMINAL_PROTOCOL_INCOMPATIBLE = 2,
    SC_CONNECTION_TERMINAL_USER_CANCELLED = 3,
    SC_CONNECTION_TERMINAL_RECOVERY_WINDOW_EXPIRED = 4,
    SC_CONNECTION_TERMINAL_IDENTIFIER_SPACE_EXHAUSTED = 5,
};

enum {
    SC_CONNECTION_TIMER_RETRY = 1,
    SC_CONNECTION_TIMER_RECOVERY_WINDOW = 2,
};

enum {
    SC_CONNECTION_PHASE_IDLE = 1,
    SC_CONNECTION_PHASE_RECOVERING = 2,
    SC_CONNECTION_PHASE_DIALING = 3,
    SC_CONNECTION_PHASE_CONNECTED = 4,
    SC_CONNECTION_PHASE_TERMINAL = 5,
    SC_CONNECTION_PHASE_CANCELLED = 6,
};

typedef struct ScConnectionRecoveryConfigV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t retry_delay_count;
    uint32_t reserved;
    uint64_t recovery_window_ms;
    uint64_t first_request_id;
    uint64_t retry_delays_ms[SC_CONNECTION_MAX_BACKOFF_STEPS];
} ScConnectionRecoveryConfigV1;

/*
 * Every field not selected by event_type must be zero. value carries only the
 * documented path-state or failure enum. Required identifiers must be nonzero.
 */
typedef struct ScConnectionRecoveryEventV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t type;
    uint32_t value;
    uint64_t generation;
    uint64_t endpoint_id;
    uint64_t attempt_id;
    uint64_t timer_token;
    uint64_t session_generation;
    uint64_t reserved;
} ScConnectionRecoveryEventV1;

typedef struct ScConnectionRecoveryEffectV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t type;
    uint32_t value;
    uint64_t generation;
    uint64_t endpoint_id;
    uint64_t attempt_id;
    uint64_t timer_token;
    uint64_t session_generation;
    uint64_t delay_ms;
    uint64_t reserved;
} ScConnectionRecoveryEffectV1;

typedef struct ScConnectionRecoverySnapshotV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t phase;
    uint32_t path_state;
    uint64_t path_generation;
    uint64_t discovery_generation;
    uint64_t endpoint_id;
    uint64_t attempt_id;
    uint64_t retry_timer_token;
    uint64_t recovery_timer_token;
    uint64_t session_generation;
    uint32_t backoff_step;
    uint32_t reserved;
} ScConnectionRecoverySnapshotV1;

typedef struct ScConnectionRecoveryV1 ScConnectionRecoveryV1;

/*
 * A handle has one owner and must be called serially. Core retains no caller
 * pointer and invokes no callback. apply writes at most
 * SC_CONNECTION_MAX_EFFECTS effects into caller-owned storage. A smaller
 * capacity returns SC_BUFFER_TOO_SMALL, stores the fixed required capacity in
 * effect_count, and leaves reducer state unchanged.
 */
ScStatus sc_connection_recovery_new_v1(
    const ScConnectionRecoveryConfigV1* config,
    ScConnectionRecoveryV1** output
);
/* Consumes every non-null aligned handle even if destructor panic maps to an error status. */
ScStatus sc_connection_recovery_free_v1(ScConnectionRecoveryV1* recovery);
ScStatus sc_connection_recovery_apply_v1(
    ScConnectionRecoveryV1* recovery,
    const ScConnectionRecoveryEventV1* event,
    ScConnectionRecoveryEffectV1* effects,
    uint32_t effect_capacity,
    uint32_t* effect_count
);
ScStatus sc_connection_recovery_snapshot_v1(
    const ScConnectionRecoveryV1* recovery,
    ScConnectionRecoverySnapshotV1* output
);

#ifdef __cplusplus
}
#endif
