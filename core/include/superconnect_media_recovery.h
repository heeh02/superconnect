#pragma once

#include <stddef.h>

#include "superconnect_ffi_types.h"

#ifdef __cplusplus
extern "C" {
#endif

enum {
    SC_MEDIA_RECOVERY_MAX_ATTEMPTS = 8,
    SC_MEDIA_RECOVERY_MAX_EFFECTS = 3,
};

enum {
    SC_MEDIA_RECOVERY_BARRIER_RECEIVER_ACCEPTANCE = 1,
    SC_MEDIA_RECOVERY_BARRIER_RECEIVER_OUTPUT = 2,
};

enum {
    SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED = 1,
    SC_MEDIA_RECOVERY_EVENT_ANCHOR_PREPARED = 2,
    SC_MEDIA_RECOVERY_EVENT_LOCAL_SUBMITTED = 3,
    SC_MEDIA_RECOVERY_EVENT_RECEIVER_ACCEPTED = 4,
    SC_MEDIA_RECOVERY_EVENT_RECEIVER_OUTPUT = 5,
    SC_MEDIA_RECOVERY_EVENT_TIMEOUT = 6,
    SC_MEDIA_RECOVERY_EVENT_STREAM_GENERATION_CHANGED = 7,
    SC_MEDIA_RECOVERY_EVENT_ROUTE_UNAVAILABLE = 8,
};

enum {
    SC_MEDIA_RECOVERY_EFFECT_PAUSE_AUXILIARY = 1,
    SC_MEDIA_RECOVERY_EFFECT_REQUEST_RELIABLE_ANCHOR = 2,
    SC_MEDIA_RECOVERY_EFFECT_SUBMIT_RELIABLE_ANCHOR = 3,
    SC_MEDIA_RECOVERY_EFFECT_ARM_TIMEOUT = 4,
    SC_MEDIA_RECOVERY_EFFECT_CANCEL_TIMEOUT = 5,
    SC_MEDIA_RECOVERY_EFFECT_RESUME_AUXILIARY = 6,
    SC_MEDIA_RECOVERY_EFFECT_FALLBACK_RELIABLE = 7,
    SC_MEDIA_RECOVERY_EFFECT_NOTIFY_RECOVERED = 8,
};

enum {
    SC_MEDIA_RECOVERY_STATE_ACTIVE = 1,
    SC_MEDIA_RECOVERY_STATE_ANCHOR_REQUESTED = 2,
    SC_MEDIA_RECOVERY_STATE_AWAITING_LOCAL_SUBMISSION = 3,
    SC_MEDIA_RECOVERY_STATE_AWAITING_RECEIVER_ACCEPTANCE = 4,
    SC_MEDIA_RECOVERY_STATE_AWAITING_ANCHOR_OUTPUT = 5,
    SC_MEDIA_RECOVERY_STATE_FALLBACK_RELIABLE = 6,
};

enum {
    SC_MEDIA_RECOVERY_FALLBACK_ATTEMPTS_EXHAUSTED = 1,
    SC_MEDIA_RECOVERY_FALLBACK_IDENTIFIER_EXHAUSTED = 2,
    SC_MEDIA_RECOVERY_FALLBACK_ROUTE_UNAVAILABLE = 3,
};

enum {
    SC_MEDIA_RECOVERY_WIRE_ANCHOR = 1,
    SC_MEDIA_RECOVERY_WIRE_ACCEPTED = 2,
    SC_MEDIA_RECOVERY_WIRE_OUTPUT = 3,
};

enum {
    SC_VIDEO_CODEC_H264_V1 = 1,
};

enum {
    SC_VIDEO_HDR_OFF_V1 = 1,
};

enum {
    SC_KEYFRAME_REQUEST_REASON_UNSPECIFIED = 0,
    SC_KEYFRAME_REQUEST_REASON_UDP_GAP = 1,
    SC_KEYFRAME_REQUEST_REASON_UDP_REASSEMBLY_OVERFLOW = 2,
    SC_KEYFRAME_REQUEST_REASON_UDP_AUTH = 3,
    SC_KEYFRAME_REQUEST_REASON_DECODER_BACKLOG = 4,
    SC_KEYFRAME_REQUEST_REASON_DECODER_INPUT_FAILURE = 5,
    SC_KEYFRAME_REQUEST_REASON_DECODER_NOT_READY = 6,
    SC_KEYFRAME_REQUEST_REASON_DECODER_ERROR = 7,
    SC_KEYFRAME_REQUEST_REASON_CONFIG_REARM = 8,
};

typedef struct ScMediaRecoveryConfigV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t barrier;
    uint32_t max_attempts;
    uint64_t stream_generation;
    uint64_t first_recovery_id;
    uint64_t first_timer_id;
    uint64_t reserved;
} ScMediaRecoveryConfigV1;

/*
 * ANCHOR_PREPARED, LOCAL_SUBMITTED, RECEIVER_ACCEPTED, and RECEIVER_OUTPUT
 * carry the nonzero (generation, recovery_id, source_frame_id) tuple. TIMEOUT
 * carries nonzero generation, recovery_id, and timer_id. Every field not
 * selected by type and every reserved field must be zero.
 */
typedef struct ScMediaRecoveryEventV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t type;
    uint32_t reserved_u32;
    uint64_t generation;
    uint64_t recovery_id;
    uint64_t timer_id;
    uint64_t source_frame_id;
    uint64_t reserved;
} ScMediaRecoveryEventV1;

/* value carries an attempt number or fallback reason only when selected by type. */
typedef struct ScMediaRecoveryEffectV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t type;
    uint32_t value;
    uint64_t generation;
    uint64_t recovery_id;
    uint64_t timer_id;
    uint64_t source_frame_id;
    uint64_t reserved;
} ScMediaRecoveryEffectV1;

typedef struct ScMediaRecoverySnapshotV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t state;
    uint32_t auxiliary_active;
    uint64_t generation;
    uint64_t recovery_id;
    uint64_t timer_id;
    uint64_t source_frame_id;
    uint32_t attempt;
    uint32_t reserved;
} ScMediaRecoverySnapshotV1;

/* Stable 56-byte canonical recovery_anchor/anchor_accepted/anchor_output CONTROL record. */
typedef struct ScMediaRecoveryWireV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t message_type;
    uint32_t reserved;
    uint64_t generation;
    uint64_t recovery_id;
    uint64_t source_frame_id;
    uint64_t reserved_u64[2];
} ScMediaRecoveryWireV1;

/* Stable 24-byte canonical request_keyframe CONTROL record. */
typedef struct ScKeyframeRequestWireV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t reason;
    uint32_t reserved;
    uint64_t reserved_u64;
} ScKeyframeRequestWireV1;

/* Stable 48-byte canonical video_config CONTROL record. refresh_rate=0 means omitted. */
typedef struct ScVideoConfigWireV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t codec;
    uint32_t hdr;
    uint32_t width;
    uint32_t height;
    uint32_t refresh_rate;
    uint8_t low_latency;
    uint8_t reserved_u8[3];
    uint64_t reserved_u64[2];
} ScVideoConfigWireV1;

typedef struct ScMediaRecoveryV1 ScMediaRecoveryV1;

/*
 * The opaque handle has one owner and must be accessed serially. Core retains
 * no caller pointer and invokes no callback. apply writes at most
 * SC_MEDIA_RECOVERY_MAX_EFFECTS effects into caller-owned storage. Capacity
 * below that fixed bound returns SC_BUFFER_TOO_SMALL, reports the bound in
 * effect_count, and leaves reducer state unchanged.
 */
ScStatus sc_media_recovery_new_v1(
    const ScMediaRecoveryConfigV1* config,
    ScMediaRecoveryV1** output
);
ScStatus sc_media_recovery_free_v1(ScMediaRecoveryV1* recovery);
ScStatus sc_media_recovery_apply_v1(
    ScMediaRecoveryV1* recovery,
    const ScMediaRecoveryEventV1* event,
    ScMediaRecoveryEffectV1* effects,
    uint32_t effect_capacity,
    uint32_t* effect_count
);
ScStatus sc_media_recovery_snapshot_v1(
    const ScMediaRecoveryV1* recovery,
    ScMediaRecoverySnapshotV1* output
);
/* Two-call caller-owned encode and atomic strict decode. */
ScStatus sc_media_recovery_wire_encode_v1(
    const ScMediaRecoveryWireV1* value,
    uint8_t* output,
    size_t output_capacity,
    size_t* needed
);
ScStatus sc_media_recovery_wire_decode_v1(
    const uint8_t* input,
    size_t input_length,
    ScMediaRecoveryWireV1* output
);
ScStatus sc_keyframe_request_wire_encode_v1(
    const ScKeyframeRequestWireV1* value,
    uint8_t* output,
    size_t output_capacity,
    size_t* needed
);
ScStatus sc_keyframe_request_wire_decode_v1(
    const uint8_t* input,
    size_t input_length,
    ScKeyframeRequestWireV1* output
);
ScStatus sc_video_config_wire_encode_v1(
    const ScVideoConfigWireV1* value,
    uint8_t* output,
    size_t output_capacity,
    size_t* needed
);
ScStatus sc_video_config_wire_decode_v1(
    const uint8_t* input,
    size_t input_length,
    ScVideoConfigWireV1* output
);

/* Receiver correlation is separate from the existing Source transaction above. */
enum {
    SC_MEDIA_RECEIVER_EVENT_MARKER = 1,
    SC_MEDIA_RECEIVER_EVENT_FRAME = 2,
    SC_MEDIA_RECEIVER_EVENT_ACCEPTED = 3,
    SC_MEDIA_RECEIVER_EVENT_OUTPUT = 4,
    SC_MEDIA_RECEIVER_EVENT_DECODER_RESET = 5,
};
enum {
    SC_MEDIA_RECEIVER_RESULT_IGNORED = 1,
    SC_MEDIA_RECEIVER_RESULT_REJECTED = 2,
    SC_MEDIA_RECEIVER_RESULT_PENDING = 3,
    SC_MEDIA_RECEIVER_RESULT_ARMED = 4,
    SC_MEDIA_RECEIVER_RESULT_BOUND = 5,
    SC_MEDIA_RECEIVER_RESULT_ACCEPTED_ACK = 6,
    SC_MEDIA_RECEIVER_RESULT_OUTPUT_ACK = 7,
    SC_MEDIA_RECEIVER_RESULT_RESET = 8,
};
enum {
    SC_MEDIA_RECEIVER_REASON_NONE = 0,
    SC_MEDIA_RECEIVER_REASON_NO_CORRELATION = 1,
    SC_MEDIA_RECEIVER_REASON_STALE_DECODER = 2,
    SC_MEDIA_RECEIVER_REASON_DUPLICATE_OR_OLDER = 3,
    SC_MEDIA_RECEIVER_REASON_FRAME_MISMATCH = 4,
    SC_MEDIA_RECEIVER_REASON_OUT_OF_ORDER = 5,
    SC_MEDIA_RECEIVER_REASON_EPOCH_MISMATCH = 6,
};

typedef struct ScMediaReceiverConfigV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint64_t decoder_generation;
    uint64_t reserved;
} ScMediaReceiverConfigV1;

/* 56 bytes. All identifiers selected by type are nonzero; unused fields are zero.
 * MARKER: target decoder_generation and complete epoch/recovery/frame tuple.
 * FRAME: current decoder_generation, epoch/frame and raw keyframe (0 or 1).
 * ACCEPTED/OUTPUT: the complete BOUND result tuple, including decoder_generation.
 * DECODER_RESET: only a strictly newer decoder_generation.
 */
typedef struct ScMediaReceiverEventV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t type;
    uint32_t keyframe;
    uint64_t decoder_generation;
    uint64_t stream_epoch;
    uint64_t recovery_id;
    uint64_t source_frame_id;
    uint64_t reserved;
} ScMediaReceiverEventV1;

/* 56 bytes. PENDING/ARMED/BOUND/ACK results carry the full tuple; others zero it. */
typedef struct ScMediaReceiverResultV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t kind;
    uint32_t reason;
    uint64_t decoder_generation;
    uint64_t stream_epoch;
    uint64_t recovery_id;
    uint64_t source_frame_id;
    uint64_t reserved;
} ScMediaReceiverResultV1;

typedef struct ScMediaReceiverV1 ScMediaReceiverV1;

/*
 * One serial owner per configured media binding, isolated by new/free. Retains
 * no caller pointer; invokes no callback and commands no ordinary codec work.
 * Native callers fence work from a closed binding before accessing its handle.
 * The first complete authenticated, validated v2 FRAME establishes stream_epoch;
 * stale decoder frames cannot establish it. A marker never switches that epoch.
 * Before the first FRAME, MARKER is only PENDING: do not rebuild the decoder.
 * A later first FRAME discards an epoch-mismatched pending marker. Pending
 * supersession compares recovery/frame only within equal epochs; across epochs
 * the latest marker remains provisional without establishing a watermark.
 *
 * MARKER accepts the current or a newer target decoder generation. Within the
 * binding epoch, higher recovery_id or same recovery_id/higher frame replaces;
 * equal/older tuples are inert even after completion or independent reset.
 * ARMED permits the native enhanced rebuild; BOUND correlates an actual keyframe.
 * A first FRAME can promote PENDING directly to BOUND (or ARMED if not matching
 * that keyframe), returning the target decoder generation. Rebuild before
 * submitting that frame, and use the returned generation for decoder facts.
 * Do not follow this atomic marker replacement with DECODER_RESET.
 * Independent DECODER_RESET clears in-flight state but retains epoch/watermarks.
 * Decoder generations must increase on replacement; exhaustion ends the binding.
 *
 * BOUND may repeat before accepted, allowing failed native submission retry.
 * Report ACCEPTED only after successful submission, OUTPUT only after its real
 * decoder output. Each ACK occurs once per tuple; out-of-order output is ignored,
 * not buffered. Native pending entries must retain the complete BOUND tuple.
 * IGNORED/REJECTED concern enhanced correlation only: ordinary unmarked IDR and
 * media must not be gated on these results. ACK bytes use the existing wire codec.
 *
 * Initialize output size/version before apply. Invalid/short/version-mismatched
 * records leave state/output unchanged. Valid calls write one result. All input,
 * output and handle memory ranges must be valid, aligned and non-overlapping;
 * larger records are accepted but only this version's prefix is accessed.
 */
ScStatus sc_media_receiver_new_v1(
    const ScMediaReceiverConfigV1* config, ScMediaReceiverV1** output);
ScStatus sc_media_receiver_free_v1(ScMediaReceiverV1* receiver);
ScStatus sc_media_receiver_apply_v1(
    ScMediaReceiverV1* receiver,
    const ScMediaReceiverEventV1* event,
    ScMediaReceiverResultV1* output);

#ifdef __cplusplus
}
#endif
