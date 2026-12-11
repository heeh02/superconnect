#include "superconnect_media_recovery.h"

#include <stddef.h>

#if defined(__cplusplus)
#define SC_MR_STATIC_ASSERT(condition, message) static_assert(condition, message)
#define SC_MR_ALIGNOF(type) alignof(type)
#else
#define SC_MR_STATIC_ASSERT(condition, message) _Static_assert(condition, message)
#define SC_MR_ALIGNOF(type) _Alignof(type)
#endif

SC_MR_STATIC_ASSERT(SC_MEDIA_RECOVERY_MAX_EFFECTS == 3, "bounded effects");
SC_MR_STATIC_ASSERT(sizeof(ScMediaRecoveryConfigV1) == 48, "config stable size");
SC_MR_STATIC_ASSERT(sizeof(ScMediaRecoveryEventV1) == 56, "event stable size");
SC_MR_STATIC_ASSERT(sizeof(ScMediaRecoveryEffectV1) == 56, "effect stable size");
SC_MR_STATIC_ASSERT(sizeof(ScMediaRecoverySnapshotV1) == 56, "snapshot stable size");
SC_MR_STATIC_ASSERT(sizeof(ScMediaRecoveryWireV1) == 56, "wire stable size");
SC_MR_STATIC_ASSERT(sizeof(ScKeyframeRequestWireV1) == 24, "keyframe wire stable size");
SC_MR_STATIC_ASSERT(sizeof(ScVideoConfigWireV1) == 48, "video config wire stable size");
SC_MR_STATIC_ASSERT(sizeof(ScMediaReceiverConfigV1) == 24, "receiver config size");
SC_MR_STATIC_ASSERT(sizeof(ScMediaReceiverEventV1) == 56, "receiver event size");
SC_MR_STATIC_ASSERT(sizeof(ScMediaReceiverResultV1) == 56, "receiver result size");
SC_MR_STATIC_ASSERT(offsetof(ScMediaReceiverEventV1, decoder_generation) == 16, "receiver decoder");
SC_MR_STATIC_ASSERT(offsetof(ScMediaReceiverResultV1, source_frame_id) == 40, "receiver frame");
#if UINTPTR_MAX == UINT64_MAX || (UINTPTR_MAX == UINT32_MAX && defined(_WIN32))
SC_MR_STATIC_ASSERT(SC_MR_ALIGNOF(ScMediaRecoveryConfigV1) == 8, "config alignment");
SC_MR_STATIC_ASSERT(SC_MR_ALIGNOF(ScMediaRecoveryEventV1) == 8, "event alignment");
SC_MR_STATIC_ASSERT(SC_MR_ALIGNOF(ScMediaRecoveryEffectV1) == 8, "effect alignment");
SC_MR_STATIC_ASSERT(SC_MR_ALIGNOF(ScMediaRecoverySnapshotV1) == 8, "snapshot alignment");
#elif UINTPTR_MAX == UINT32_MAX
SC_MR_STATIC_ASSERT(SC_MR_ALIGNOF(ScMediaRecoveryConfigV1) == 4, "config alignment");
SC_MR_STATIC_ASSERT(SC_MR_ALIGNOF(ScMediaRecoveryEventV1) == 4, "event alignment");
SC_MR_STATIC_ASSERT(SC_MR_ALIGNOF(ScMediaRecoveryEffectV1) == 4, "effect alignment");
SC_MR_STATIC_ASSERT(SC_MR_ALIGNOF(ScMediaRecoverySnapshotV1) == 4, "snapshot alignment");
#else
#error "unsupported pointer width"
#endif
SC_MR_STATIC_ASSERT(offsetof(ScMediaRecoveryConfigV1, stream_generation) == 16, "config generation");
SC_MR_STATIC_ASSERT(offsetof(ScMediaRecoveryEventV1, generation) == 16, "event generation");
SC_MR_STATIC_ASSERT(offsetof(ScMediaRecoveryEventV1, source_frame_id) == 40, "event source frame");
SC_MR_STATIC_ASSERT(offsetof(ScMediaRecoveryEffectV1, timer_id) == 32, "effect timer");
SC_MR_STATIC_ASSERT(offsetof(ScMediaRecoverySnapshotV1, attempt) == 48, "snapshot attempt");

static ScStatus (*const recovery_new)(
    const ScMediaRecoveryConfigV1*, ScMediaRecoveryV1**) = sc_media_recovery_new_v1;
static ScStatus (*const recovery_free)(ScMediaRecoveryV1*) = sc_media_recovery_free_v1;
static ScStatus (*const recovery_apply)(
    ScMediaRecoveryV1*,
    const ScMediaRecoveryEventV1*,
    ScMediaRecoveryEffectV1*,
    uint32_t,
    uint32_t*) = sc_media_recovery_apply_v1;
static ScStatus (*const recovery_snapshot)(
    const ScMediaRecoveryV1*, ScMediaRecoverySnapshotV1*) = sc_media_recovery_snapshot_v1;
static ScStatus (*const recovery_wire_encode)(
    const ScMediaRecoveryWireV1*, uint8_t*, size_t, size_t*) = sc_media_recovery_wire_encode_v1;
static ScStatus (*const recovery_wire_decode)(
    const uint8_t*, size_t, ScMediaRecoveryWireV1*) = sc_media_recovery_wire_decode_v1;
static ScStatus (*const keyframe_wire_encode)(
    const ScKeyframeRequestWireV1*, uint8_t*, size_t, size_t*) = sc_keyframe_request_wire_encode_v1;
static ScStatus (*const keyframe_wire_decode)(
    const uint8_t*, size_t, ScKeyframeRequestWireV1*) = sc_keyframe_request_wire_decode_v1;
static ScStatus (*const video_config_wire_encode)(
    const ScVideoConfigWireV1*, uint8_t*, size_t, size_t*) = sc_video_config_wire_encode_v1;
static ScStatus (*const video_config_wire_decode)(
    const uint8_t*, size_t, ScVideoConfigWireV1*) = sc_video_config_wire_decode_v1;

/* Executed against the real archive by the scoped receiver C behavior check. */
static int receiver_behavior(void) {
    ScMediaReceiverConfigV1 config = {0, 0, 0, 0};
    ScMediaReceiverEventV1 event = {0, 0, 0, 0, 0, 0, 0, 0, 0};
    ScMediaReceiverResultV1 result = {0, 0, 0, 0, 0, 0, 0, 0, 0};
    ScMediaReceiverV1* receiver = NULL;
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.decoder_generation = 1;
    if (sc_media_receiver_new_v1(&config, &receiver) != SC_OK) return 20;
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = SC_MEDIA_RECEIVER_EVENT_MARKER;
    event.decoder_generation = 2;
    event.stream_epoch = 7;
    event.recovery_id = 3;
    event.source_frame_id = 10;
    result.struct_size = sizeof(result);
    result.api_version = SC_API_VERSION_V1;
    if (sc_media_receiver_apply_v1(receiver, &event, &result) != SC_OK
        || result.kind != SC_MEDIA_RECEIVER_RESULT_PENDING) return 21;
    event.type = SC_MEDIA_RECEIVER_EVENT_FRAME;
    event.decoder_generation = 1;
    event.recovery_id = 0;
    event.keyframe = 1;
    if (sc_media_receiver_apply_v1(receiver, &event, &result) != SC_OK
        || result.kind != SC_MEDIA_RECEIVER_RESULT_BOUND
        || result.decoder_generation != 2 || result.recovery_id != 3) return 22;
    event.type = SC_MEDIA_RECEIVER_EVENT_ACCEPTED;
    event.decoder_generation = result.decoder_generation;
    event.recovery_id = result.recovery_id;
    event.keyframe = 0;
    if (sc_media_receiver_apply_v1(receiver, &event, &result) != SC_OK
        || result.kind != SC_MEDIA_RECEIVER_RESULT_ACCEPTED_ACK) return 23;
    event.type = SC_MEDIA_RECEIVER_EVENT_OUTPUT;
    if (sc_media_receiver_apply_v1(receiver, &event, &result) != SC_OK
        || result.kind != SC_MEDIA_RECEIVER_RESULT_OUTPUT_ACK) return 24;
    if (sc_media_receiver_apply_v1(receiver, &event, &result) != SC_OK
        || result.kind != SC_MEDIA_RECEIVER_RESULT_IGNORED) return 25;
    return sc_media_receiver_free_v1(receiver) == SC_OK ? 0 : 26;
}

int main(void) {
    return recovery_new == NULL || recovery_free == NULL || recovery_apply == NULL
        || recovery_snapshot == NULL || recovery_wire_encode == NULL
        || recovery_wire_decode == NULL || keyframe_wire_encode == NULL
        || keyframe_wire_decode == NULL || video_config_wire_encode == NULL
        || video_config_wire_decode == NULL || receiver_behavior();
}
