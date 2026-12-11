#include "superconnect_core.h"

#include <stddef.h>

#if defined(__cplusplus)
#define SC_STATIC_ASSERT(condition, message) static_assert(condition, message)
#define SC_ALIGNOF(type) alignof(type)
#else
#define SC_STATIC_ASSERT(condition, message) _Static_assert(condition, message)
#define SC_ALIGNOF(type) _Alignof(type)
#endif

SC_STATIC_ASSERT(SC_CORE_RELEASE_POINTER_BITS == 64, "release FFI targets are 64-bit only");
SC_STATIC_ASSERT(offsetof(ScFrameDecoderConfigV1, struct_size) == 0, "config size prefix");
SC_STATIC_ASSERT(offsetof(ScFrameDecoderConfigV1, api_version) == 4, "config version prefix");
SC_STATIC_ASSERT(SC_DECODER_POISONED == 9, "decoder poisoned status");
SC_STATIC_ASSERT(sizeof(ScInputEventV1) == 56, "input v1 stable size");
SC_STATIC_ASSERT(sizeof(ScAdmissionConfigV1) == 16, "umbrella admission config");
SC_STATIC_ASSERT(offsetof(ScInputEventV1, struct_size) == 0, "input v1 size prefix");
SC_STATIC_ASSERT(offsetof(ScInputEventV1, api_version) == 4, "input v1 version prefix");
SC_STATIC_ASSERT(offsetof(ScInputEventV1, type) == 8, "input v1 type offset");
SC_STATIC_ASSERT(offsetof(ScInputEventV1, reserved) == 12, "input v1 explicit padding");
SC_STATIC_ASSERT(offsetof(ScInputEventV1, timestamp_ms) == 16, "input v1 timestamp offset");
SC_STATIC_ASSERT(offsetof(ScInputEventV1, x) == 24, "input v1 float offset");
SC_STATIC_ASSERT(offsetof(ScInputEventV1, key_code) == 52, "input v1 key offset");
SC_STATIC_ASSERT(offsetof(ScInputEventV1, pointer_id) == 54, "input v1 pointer offset");

#if UINTPTR_MAX == UINT64_MAX
SC_STATIC_ASSERT(sizeof(ScFrameDecoderConfigV1) == 16, "64-bit config size");
SC_STATIC_ASSERT(SC_ALIGNOF(ScFrameDecoderConfigV1) == 8, "64-bit config alignment");
SC_STATIC_ASSERT(sizeof(ScFrameV1) == 32, "64-bit frame size");
SC_STATIC_ASSERT(SC_ALIGNOF(ScFrameV1) == 8, "64-bit frame alignment");
SC_STATIC_ASSERT(sizeof(ScFrameViewV1) == 40, "64-bit view size");
SC_STATIC_ASSERT(SC_ALIGNOF(ScFrameViewV1) == 8, "64-bit view alignment");
#elif UINTPTR_MAX == UINT32_MAX
SC_STATIC_ASSERT(sizeof(ScFrameDecoderConfigV1) >= 12, "32-bit config known prefix");
SC_STATIC_ASSERT(SC_ALIGNOF(ScFrameDecoderConfigV1) >= 4, "32-bit config alignment");
SC_STATIC_ASSERT(sizeof(ScFrameV1) >= 20, "32-bit frame known fields");
SC_STATIC_ASSERT(SC_ALIGNOF(ScFrameV1) >= 4, "32-bit frame alignment");
SC_STATIC_ASSERT(offsetof(ScFrameViewV1, payload) == 12, "32-bit view payload offset");
SC_STATIC_ASSERT(offsetof(ScFrameViewV1, payload_length) == 16, "32-bit view length offset");
SC_STATIC_ASSERT(
    offsetof(ScFrameViewV1, generation) >= 20,
    "32-bit view generation follows pointer fields"
);
SC_STATIC_ASSERT(SC_ALIGNOF(ScFrameViewV1) >= 4, "32-bit view minimum alignment");
#else
#error "unsupported pointer width"
#endif

static uint32_t (*const core_version)(void) = sc_core_abi_version_v1;
static ScStatus (*const encode_v1)(
    const ScFrameV1*, uint8_t*, size_t, size_t*) = sc_frame_encode_v1;
static ScStatus (*const encode_header_v1)(
    uint8_t, uint8_t, size_t, uint8_t*, size_t, size_t*) = sc_frame_encode_header_v1;
static ScStatus (*const input_encode_v1)(
    const ScInputEventV1*, uint8_t*, size_t, size_t*) = sc_input_encode_v1;
static ScStatus (*const input_decode_v1)(
    const uint8_t*, size_t, ScInputEventV1*) = sc_input_decode_v1;
static ScStatus (*const decoder_new_v1)(
    const ScFrameDecoderConfigV1*, ScFrameDecoderV1**) = sc_frame_decoder_new_v1;
static ScStatus (*const decoder_push_v1)(
    ScFrameDecoderV1*, const uint8_t*, size_t) = sc_frame_decoder_push_v1;
static ScStatus (*const decoder_next_v1)(
    ScFrameDecoderV1*, ScFrameViewV1*) = sc_frame_decoder_next_v1;
static ScStatus (*const decoder_consume_v1)(
    ScFrameDecoderV1*, uint64_t) = sc_frame_decoder_consume_v1;
static ScStatus (*const admission_new_v1)(
    const ScAdmissionConfigV1*, ScAdmissionV1**) = sc_admission_new_v1;
int main(void) {
    return core_version == NULL || encode_v1 == NULL || encode_header_v1 == NULL
        || input_encode_v1 == NULL || input_decode_v1 == NULL || decoder_new_v1 == NULL
        || decoder_push_v1 == NULL || decoder_next_v1 == NULL || decoder_consume_v1 == NULL
        || admission_new_v1 == NULL;
}
