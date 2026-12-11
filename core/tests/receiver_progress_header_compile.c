#include "superconnect_receiver_progress.h"

#include <stddef.h>

#if defined(__cplusplus)
#define SC_RP_STATIC_ASSERT(condition, message) static_assert(condition, message)
#define SC_RP_ALIGNOF(type) alignof(type)
#else
#define SC_RP_STATIC_ASSERT(condition, message) _Static_assert(condition, message)
#define SC_RP_ALIGNOF(type) _Alignof(type)
#endif

SC_RP_STATIC_ASSERT(SC_RECEIVER_PROGRESS_MAX_TRACKED_FRAMES == 64, "bounded frames");
SC_RP_STATIC_ASSERT(SC_RECEIVER_PROGRESS_STAGE_COUNT == 5, "five receiver stages");
SC_RP_STATIC_ASSERT(SC_RECEIVER_PROGRESS_EVENT_OBSERVATION_ENDED == 10,
                    "additive observation terminal");
SC_RP_STATIC_ASSERT(SC_RECEIVER_PROGRESS_EFFECT_OBSERVATION_ENDED == 5,
                    "additive observation effect");
SC_RP_STATIC_ASSERT(sizeof(ScReceiverProgressConfigV1) == 32, "config stable size");
SC_RP_STATIC_ASSERT(sizeof(ScReceiverProgressEventV1) == 56, "event stable size");
SC_RP_STATIC_ASSERT(sizeof(ScReceiverProgressEffectV1) == 72, "effect stable size");
SC_RP_STATIC_ASSERT(sizeof(ScReceiverProgressSnapshotV1) == 384, "snapshot stable size");
SC_RP_STATIC_ASSERT(sizeof(ScReceiverProgressWireV1) == 72, "wire stable size");

#if UINTPTR_MAX == UINT64_MAX || (UINTPTR_MAX == UINT32_MAX && defined(_WIN32))
SC_RP_STATIC_ASSERT(SC_RP_ALIGNOF(ScReceiverProgressConfigV1) == 8, "config alignment");
SC_RP_STATIC_ASSERT(SC_RP_ALIGNOF(ScReceiverProgressEventV1) == 8, "event alignment");
SC_RP_STATIC_ASSERT(SC_RP_ALIGNOF(ScReceiverProgressEffectV1) == 8, "effect alignment");
SC_RP_STATIC_ASSERT(SC_RP_ALIGNOF(ScReceiverProgressSnapshotV1) == 8, "snapshot alignment");
SC_RP_STATIC_ASSERT(SC_RP_ALIGNOF(ScReceiverProgressWireV1) == 8, "wire alignment");
#elif UINTPTR_MAX == UINT32_MAX
SC_RP_STATIC_ASSERT(SC_RP_ALIGNOF(ScReceiverProgressConfigV1) == 4, "config alignment");
SC_RP_STATIC_ASSERT(SC_RP_ALIGNOF(ScReceiverProgressEventV1) == 4, "event alignment");
SC_RP_STATIC_ASSERT(SC_RP_ALIGNOF(ScReceiverProgressEffectV1) == 4, "effect alignment");
SC_RP_STATIC_ASSERT(SC_RP_ALIGNOF(ScReceiverProgressSnapshotV1) == 4, "snapshot alignment");
SC_RP_STATIC_ASSERT(SC_RP_ALIGNOF(ScReceiverProgressWireV1) == 4, "wire alignment");
#else
#error "unsupported pointer width"
#endif

SC_RP_STATIC_ASSERT(offsetof(ScReceiverProgressConfigV1, session_generation) == 16, "config gen");
SC_RP_STATIC_ASSERT(offsetof(ScReceiverProgressEventV1, session_generation) == 24, "event gen");
SC_RP_STATIC_ASSERT(offsetof(ScReceiverProgressEffectV1, session_generation) == 40, "effect gen");
SC_RP_STATIC_ASSERT(offsetof(ScReceiverProgressSnapshotV1, stage_counts) == 64, "stage counts");
SC_RP_STATIC_ASSERT(offsetof(ScReceiverProgressSnapshotV1, ignored_counts) == 248, "ignored");
SC_RP_STATIC_ASSERT(
    offsetof(ScReceiverProgressSnapshotV1, bottleneck_source_frame_id) == 320,
    "bottleneck frame"
);
SC_RP_STATIC_ASSERT(offsetof(ScReceiverProgressSnapshotV1, reserved_u64) == 368, "reserved tail");
SC_RP_STATIC_ASSERT(offsetof(ScReceiverProgressWireV1, decoder_generation) == 16, "wire decoder");
SC_RP_STATIC_ASSERT(offsetof(ScReceiverProgressWireV1, stage_counts) == 24, "wire counts");
SC_RP_STATIC_ASSERT(
    offsetof(ScReceiverProgressWireV1, latest_source_frame_ids) == 56,
    "wire frame ids"
);

static ScStatus (*const progress_new)(
    const ScReceiverProgressConfigV1*, ScReceiverProgressV1**) = sc_receiver_progress_new_v1;
static ScStatus (*const progress_free)(ScReceiverProgressV1*) = sc_receiver_progress_free_v1;
static ScStatus (*const progress_apply)(
    ScReceiverProgressV1*,
    const ScReceiverProgressEventV1*,
    ScReceiverProgressEffectV1*) = sc_receiver_progress_apply_v1;
static ScStatus (*const progress_snapshot)(
    const ScReceiverProgressV1*,
    uint64_t,
    ScReceiverProgressSnapshotV1*) = sc_receiver_progress_snapshot_v1;
static ScStatus (*const progress_wire_encode)(
    const ScReceiverProgressWireV1*, uint8_t*, size_t, size_t*) =
    sc_receiver_progress_wire_encode_v1;
static ScStatus (*const progress_wire_decode)(
    const uint8_t*, size_t, ScReceiverProgressWireV1*) = sc_receiver_progress_wire_decode_v1;

int main(void) {
    return progress_new == NULL || progress_free == NULL || progress_apply == NULL ||
           progress_snapshot == NULL || progress_wire_encode == NULL ||
           progress_wire_decode == NULL;
}
