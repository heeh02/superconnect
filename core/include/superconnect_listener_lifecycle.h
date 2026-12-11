#pragma once

#include "superconnect_ffi_types.h"

#ifdef __cplusplus
extern "C" {
#endif

enum {
    SC_LISTENER_MAX_BACKOFF_STEPS = 8,
    SC_LISTENER_MAX_EFFECTS = 8,
};

enum {
    SC_LISTENER_EVENT_APP_STARTED = 1,
    SC_LISTENER_EVENT_APP_STOPPED = 2,
    SC_LISTENER_EVENT_WIRELESS_ENDPOINT_AVAILABLE = 3,
    SC_LISTENER_EVENT_WIRELESS_ENDPOINT_CHANGED = 4,
    SC_LISTENER_EVENT_WIRELESS_ENDPOINT_UNAVAILABLE = 5,
    SC_LISTENER_EVENT_BIND_SUCCEEDED = 6,
    SC_LISTENER_EVENT_BIND_FAILED = 7,
    SC_LISTENER_EVENT_TIMER_FIRED = 8,
};

enum {
    SC_LISTENER_EFFECT_START_LISTENER = 1,
    SC_LISTENER_EFFECT_STOP_LISTENER = 2,
    SC_LISTENER_EFFECT_ARM_TIMER = 3,
    SC_LISTENER_EFFECT_CANCEL_TIMER = 4,
    SC_LISTENER_EFFECT_STATUS = 5,
};

enum {
    SC_LISTENER_ROUTE_NONE = 0,
    SC_LISTENER_ROUTE_WIRED = 1,
    SC_LISTENER_ROUTE_WIRELESS = 2,
};

enum {
    SC_LISTENER_STATUS_APP_STARTED = 1,
    SC_LISTENER_STATUS_APP_STOPPED = 2,
    SC_LISTENER_STATUS_BINDING = 3,
    SC_LISTENER_STATUS_LISTENING = 4,
    SC_LISTENER_STATUS_RETRY_SCHEDULED = 5,
    SC_LISTENER_STATUS_ENDPOINT_UNAVAILABLE = 6,
    SC_LISTENER_STATUS_ROUTE_STOPPED = 7,
    SC_LISTENER_STATUS_IDENTIFIER_SPACE_EXHAUSTED = 8,
};

enum {
    SC_LISTENER_PHASE_STOPPED = 1,
    SC_LISTENER_PHASE_BINDING = 2,
    SC_LISTENER_PHASE_LISTENING = 3,
    SC_LISTENER_PHASE_WAITING_RETRY = 4,
};

typedef struct ScListenerLifecycleConfigV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t wired_enabled;
    uint32_t retry_delay_count;
    uint64_t first_operation_id;
    uint64_t retry_delays_ms[SC_LISTENER_MAX_BACKOFF_STEPS];
    uint64_t reserved;
} ScListenerLifecycleConfigV1;

/*
 * Endpoint generations identify opaque wireless endpoint snapshots retained by
 * the driver. Core never receives an address or platform listener object.
 * Fields not selected by type must be zero; required identifiers are nonzero.
 */
typedef struct ScListenerLifecycleEventV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t type;
    uint32_t route;
    uint64_t endpoint_generation;
    uint64_t attempt_id;
    uint64_t timer_token;
    uint64_t reserved;
} ScListenerLifecycleEventV1;

typedef struct ScListenerLifecycleEffectV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t type;
    uint32_t route;
    uint32_t status;
    uint32_t backoff_step;
    uint64_t endpoint_generation;
    uint64_t attempt_id;
    uint64_t timer_token;
    uint64_t delay_ms;
    uint64_t reserved;
} ScListenerLifecycleEffectV1;

typedef struct ScListenerLifecycleSnapshotV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t running;
    uint32_t wired_enabled;
    uint64_t wireless_observation_generation;
    uint64_t wireless_endpoint_generation;
    uint32_t wired_phase;
    uint32_t wireless_phase;
    uint64_t wired_attempt_id;
    uint64_t wireless_attempt_id;
    uint64_t wired_retry_token;
    uint64_t wireless_retry_token;
    uint32_t wired_backoff_step;
    uint32_t wireless_backoff_step;
    uint64_t next_operation_id;
    uint64_t reserved;
} ScListenerLifecycleSnapshotV1;

typedef struct ScListenerLifecycleV1 ScListenerLifecycleV1;

/*
 * A handle has one owner and must be called serially. Core creates no thread,
 * retains no caller pointer, and invokes no callback. apply writes into bounded
 * caller-owned storage. A capacity below SC_LISTENER_MAX_EFFECTS returns
 * SC_BUFFER_TOO_SMALL without advancing reducer state.
 */
ScStatus sc_listener_lifecycle_new_v1(
    const ScListenerLifecycleConfigV1* config,
    ScListenerLifecycleV1** output
);
ScStatus sc_listener_lifecycle_free_v1(ScListenerLifecycleV1* lifecycle);
ScStatus sc_listener_lifecycle_apply_v1(
    ScListenerLifecycleV1* lifecycle,
    const ScListenerLifecycleEventV1* event,
    ScListenerLifecycleEffectV1* effects,
    uint32_t effect_capacity,
    uint32_t* effect_count
);
ScStatus sc_listener_lifecycle_snapshot_v1(
    const ScListenerLifecycleV1* lifecycle,
    ScListenerLifecycleSnapshotV1* output
);

#ifdef __cplusplus
}
#endif
