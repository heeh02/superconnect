#pragma once

#include "superconnect_ffi_types.h"

#ifdef __cplusplus
extern "C" {
#endif

enum {
    SC_SOURCE_LIFECYCLE_MAX_EFFECTS = 1,
};

enum {
    SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED = 1,
    SC_SOURCE_LIFECYCLE_EVENT_STOP_REQUESTED = 2,
    SC_SOURCE_LIFECYCLE_EVENT_STOP_DRAINED = 3,
};

enum {
    SC_SOURCE_LIFECYCLE_EFFECT_START_DRIVERS = 1,
    SC_SOURCE_LIFECYCLE_EFFECT_STOP_DRIVERS = 2,
    SC_SOURCE_LIFECYCLE_EFFECT_STOPPED = 3,
    SC_SOURCE_LIFECYCLE_EFFECT_REJECTED = 4,
};

enum {
    SC_SOURCE_LIFECYCLE_REJECTION_NONE = 0,
    SC_SOURCE_LIFECYCLE_REJECTION_ALREADY_RUNNING = 1,
    SC_SOURCE_LIFECYCLE_REJECTION_GENERATION_EXHAUSTED = 2,
};

enum {
    SC_SOURCE_LIFECYCLE_PHASE_IDLE = 1,
    SC_SOURCE_LIFECYCLE_PHASE_RUNNING = 2,
    SC_SOURCE_LIFECYCLE_PHASE_STOPPING = 3,
    SC_SOURCE_LIFECYCLE_PHASE_STOPPED = 4,
};

typedef struct ScSourceLifecycleConfigV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint64_t first_generation;
    uint64_t reserved;
} ScSourceLifecycleConfigV1;

/* Only STOP_DRAINED carries a nonzero generation. All reserved fields are zero. */
typedef struct ScSourceLifecycleEventV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t type;
    uint32_t reserved0;
    uint64_t generation;
    uint64_t reserved;
} ScSourceLifecycleEventV1;

/*
 * REJECTED alone carries a rejection value. STOPPED may carry generation zero
 * when an idle source becomes stopped without any driver drain.
 */
typedef struct ScSourceLifecycleEffectV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t type;
    uint32_t rejection;
    uint64_t generation;
    uint64_t reserved;
} ScSourceLifecycleEffectV1;

typedef struct ScSourceLifecycleSnapshotV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t phase;
    uint32_t reserved0;
    uint64_t active_generation;
    uint64_t last_generation;
    uint64_t reserved;
} ScSourceLifecycleSnapshotV1;

typedef struct ScSourceLifecycleV1 ScSourceLifecycleV1;

/*
 * A handle has one owner and must be called serially. Core stores no platform
 * object, creates no thread, and invokes no callback. The caller pulls at most
 * SC_SOURCE_LIFECYCLE_MAX_EFFECTS after each event. A shorter capacity returns
 * SC_BUFFER_TOO_SMALL without advancing state.
 */
ScStatus sc_source_lifecycle_new_v1(
    const ScSourceLifecycleConfigV1* config,
    ScSourceLifecycleV1** output
);
/* Consumes every non-null aligned handle even if destructor panic maps to an error status. */
ScStatus sc_source_lifecycle_free_v1(ScSourceLifecycleV1* lifecycle);
ScStatus sc_source_lifecycle_apply_v1(
    ScSourceLifecycleV1* lifecycle,
    const ScSourceLifecycleEventV1* event,
    ScSourceLifecycleEffectV1* effects,
    uint32_t effect_capacity,
    uint32_t* effect_count
);
ScStatus sc_source_lifecycle_accepts_callback_v1(
    const ScSourceLifecycleV1* lifecycle,
    uint64_t generation,
    uint32_t* accepted
);
ScStatus sc_source_lifecycle_snapshot_v1(
    const ScSourceLifecycleV1* lifecycle,
    ScSourceLifecycleSnapshotV1* output
);

#ifdef __cplusplus
}
#endif
