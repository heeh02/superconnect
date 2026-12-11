#pragma once

#include <stddef.h>

#include "superconnect_ffi_types.h"

#ifdef __cplusplus
extern "C" {
#endif

enum {
    SC_RECEIVER_PROGRESS_MAX_TRACKED_FRAMES = 64,
    SC_RECEIVER_PROGRESS_STAGE_COUNT = 5,
    SC_RECEIVER_PROGRESS_TRANSITION_COUNT = 4,
    SC_RECEIVER_PROGRESS_IGNORE_REASON_COUNT = 9,
};

enum {
    SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE = 1,
    SC_RECEIVER_PROGRESS_EVENT_DECODER_SUBMIT = 2,
    SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT = 3,
    SC_RECEIVER_PROGRESS_EVENT_RENDER_CALLED = 4,
    SC_RECEIVER_PROGRESS_EVENT_PRESENTED = 5,
    SC_RECEIVER_PROGRESS_EVENT_AWAITING_ANCHOR = 6,
    SC_RECEIVER_PROGRESS_EVENT_RECOVERY_STARTED = 7,
    SC_RECEIVER_PROGRESS_EVENT_FATAL = 8,
    SC_RECEIVER_PROGRESS_EVENT_RESET = 9,
    /* Retires a RenderCalled frame when no trustworthy Presented fact can exist. */
    SC_RECEIVER_PROGRESS_EVENT_OBSERVATION_ENDED = 10,
};

enum {
    SC_RECEIVER_PROGRESS_STAGE_RECEIVER_COMPLETE = 1,
    SC_RECEIVER_PROGRESS_STAGE_DECODER_SUBMIT = 2,
    SC_RECEIVER_PROGRESS_STAGE_DECODER_OUTPUT = 3,
    SC_RECEIVER_PROGRESS_STAGE_RENDER_CALLED = 4,
    SC_RECEIVER_PROGRESS_STAGE_PRESENTED = 5,
};

enum {
    SC_RECEIVER_PROGRESS_PHASE_AWAITING_ANCHOR = 1,
    SC_RECEIVER_PROGRESS_PHASE_ACTIVE = 2,
    SC_RECEIVER_PROGRESS_PHASE_RECOVERING = 3,
    SC_RECEIVER_PROGRESS_PHASE_FATAL = 4,
};

enum {
    SC_RECEIVER_PROGRESS_FATAL_DECODER = 1,
    SC_RECEIVER_PROGRESS_FATAL_RENDERER = 2,
    SC_RECEIVER_PROGRESS_FATAL_SURFACE = 3,
    SC_RECEIVER_PROGRESS_FATAL_INTERNAL = 4,
};

enum {
    SC_RECEIVER_PROGRESS_EFFECT_STAGE_RECORDED = 1,
    SC_RECEIVER_PROGRESS_EFFECT_PHASE_CHANGED = 2,
    SC_RECEIVER_PROGRESS_EFFECT_FATAL_LATCHED = 3,
    SC_RECEIVER_PROGRESS_EFFECT_IGNORED = 4,
    SC_RECEIVER_PROGRESS_EFFECT_OBSERVATION_ENDED = 5,
};

enum {
    SC_RECEIVER_PROGRESS_EFFECT_FLAG_TRACKED = 1u << 0,
    SC_RECEIVER_PROGRESS_EFFECT_FLAG_ANCHOR_ACTIVATED = 1u << 1,
};

enum {
    SC_RECEIVER_PROGRESS_IGNORE_STALE_GENERATION = 1,
    SC_RECEIVER_PROGRESS_IGNORE_DUPLICATE = 2,
    SC_RECEIVER_PROGRESS_IGNORE_OUT_OF_ORDER = 3,
    SC_RECEIVER_PROGRESS_IGNORE_CAPACITY = 4,
    SC_RECEIVER_PROGRESS_IGNORE_INVALID_FACT = 5,
    SC_RECEIVER_PROGRESS_IGNORE_TIMESTAMP_REGRESSION = 6,
    SC_RECEIVER_PROGRESS_IGNORE_STALE_FRAME = 7,
    SC_RECEIVER_PROGRESS_IGNORE_AWAITING_ANCHOR = 8,
    SC_RECEIVER_PROGRESS_IGNORE_FATAL = 9,
};

enum {
    SC_RECEIVER_PROGRESS_BOTTLENECK_NONE = 0,
    SC_RECEIVER_PROGRESS_BOTTLENECK_AWAITING_ANCHOR = 1,
    SC_RECEIVER_PROGRESS_BOTTLENECK_DECODER_SUBMIT = 2,
    SC_RECEIVER_PROGRESS_BOTTLENECK_DECODER_OUTPUT = 3,
    SC_RECEIVER_PROGRESS_BOTTLENECK_RENDER_CALLED = 4,
    SC_RECEIVER_PROGRESS_BOTTLENECK_PRESENTED = 5,
    SC_RECEIVER_PROGRESS_BOTTLENECK_FATAL = 6,
};

/* Stable 32-byte layout on supported 32-bit and 64-bit C ABIs. */
typedef struct ScReceiverProgressConfigV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t max_tracked_frames;
    uint32_t reserved;
    uint64_t session_generation;
    uint64_t started_at_us;
} ScReceiverProgressConfigV1;

/* Stable 56-byte layout. Timestamps are receiver monotonic-clock microseconds. */
typedef struct ScReceiverProgressEventV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t type;
    uint32_t anchor;
    uint32_t fatal_reason;
    uint32_t reserved;
    uint64_t session_generation;
    uint64_t source_frame_id;
    uint64_t observed_at_us;
    uint64_t reserved_u64;
} ScReceiverProgressEventV1;

/* Stable 72-byte diagnostic effect. It commands no platform operation. */
typedef struct ScReceiverProgressEffectV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t type;
    uint32_t stage;
    uint32_t phase;
    uint32_t previous_phase;
    uint32_t ignore_reason;
    uint32_t fatal_reason;
    uint32_t flags;
    uint32_t reserved;
    uint64_t session_generation;
    uint64_t source_frame_id;
    uint64_t flushed_frames;
    uint64_t reserved_u64;
} ScReceiverProgressEffectV1;

/* Stable 384-byte pull snapshot on supported 32-bit and 64-bit C ABIs. */
typedef struct ScReceiverProgressSnapshotV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t phase;
    uint32_t fatal_reason;
    uint32_t bottleneck_stage;
    uint32_t tracked_frames;
    uint32_t in_flight_frames;
    uint32_t reserved;
    uint64_t session_generation;
    uint64_t phase_since_us;
    uint64_t phase_age_us;
    uint64_t latest_event_at_us;
    /* Lifetime counters never decrease across RESET. */
    uint64_t stage_counts[SC_RECEIVER_PROGRESS_STAGE_COUNT];
    /* Latest identifiers/timestamps and latency windows are for the current generation. */
    uint64_t latest_source_frame_ids[SC_RECEIVER_PROGRESS_STAGE_COUNT];
    uint64_t latest_observed_at_us[SC_RECEIVER_PROGRESS_STAGE_COUNT];
    uint64_t last_stage_latency_us[SC_RECEIVER_PROGRESS_TRANSITION_COUNT];
    uint64_t max_stage_latency_us[SC_RECEIVER_PROGRESS_TRANSITION_COUNT];
    /* Duplicate facts are strictly idempotent, so their diagnostic slot stays unchanged. */
    uint64_t ignored_counts[SC_RECEIVER_PROGRESS_IGNORE_REASON_COUNT];
    uint64_t bottleneck_source_frame_id;
    uint64_t bottleneck_since_us;
    uint64_t bottleneck_age_us;
    uint64_t reset_count;
    uint64_t recovery_count;
    uint64_t fatal_count;
    uint64_t reserved_u64[2];
} ScReceiverProgressSnapshotV1;

/* Stable 72-byte canonical receiver_progress CONTROL record. */
typedef struct ScReceiverProgressWireV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t session_generation;
    uint32_t awaiting_keyframe;
    uint64_t decoder_generation;
    uint64_t stage_counts[SC_RECEIVER_PROGRESS_TRANSITION_COUNT];
    uint32_t latest_source_frame_ids[SC_RECEIVER_PROGRESS_TRANSITION_COUNT];
} ScReceiverProgressWireV1;

typedef struct ScReceiverProgressV1 ScReceiverProgressV1;

/*
 * The handle has exactly one owner and must be accessed serially. Core retains
 * no caller pointer and owns no socket, codec, surface, clock, timer, or UI.
 * RECEIVER_COMPLETE means a full access unit was assembled and validated at
 * the receiver; sender-side admission/content-processed is never this fact.
 * DECODER_SUBMIT is recorded only after the receiver codec accepts the input.
 * OBSERVATION_ENDED is accepted only after RENDER_CALLED. It frees bounded
 * tracking state without advancing or incrementing PRESENTED.
 */
ScStatus sc_receiver_progress_new_v1(
    const ScReceiverProgressConfigV1* config,
    ScReceiverProgressV1** output
);
ScStatus sc_receiver_progress_free_v1(ScReceiverProgressV1* progress);
ScStatus sc_receiver_progress_apply_v1(
    ScReceiverProgressV1* progress,
    const ScReceiverProgressEventV1* event,
    ScReceiverProgressEffectV1* output
);
ScStatus sc_receiver_progress_snapshot_v1(
    const ScReceiverProgressV1* progress,
    uint64_t observed_at_us,
    ScReceiverProgressSnapshotV1* output
);
/*
 * Two-call caller-owned output. On SC_BUFFER_TOO_SMALL, needed is populated and
 * output is untouched. Decode initializes no defaults and commits output only
 * after the complete strict ASCII schema has been accepted.
 */
ScStatus sc_receiver_progress_wire_encode_v1(
    const ScReceiverProgressWireV1* value,
    uint8_t* output,
    size_t output_capacity,
    size_t* needed
);
ScStatus sc_receiver_progress_wire_decode_v1(
    const uint8_t* input,
    size_t input_length,
    ScReceiverProgressWireV1* output
);

#ifdef __cplusplus
}
#endif
