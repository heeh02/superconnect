#include "superconnect_video_meta.h"

#include <stddef.h>

#if defined(__cplusplus)
#define SC_VM_STATIC_ASSERT(condition, message) static_assert(condition, message)
#define SC_VM_ALIGNOF(type) alignof(type)
#else
#define SC_VM_STATIC_ASSERT(condition, message) _Static_assert(condition, message)
#define SC_VM_ALIGNOF(type) _Alignof(type)
#endif

SC_VM_STATIC_ASSERT(sizeof(ScVideoMetaV1) == 48, "meta stable size");
SC_VM_STATIC_ASSERT(sizeof(ScVideoMetaDecodeV1) == 56, "decode stable size");
#if UINTPTR_MAX == UINT64_MAX || (UINTPTR_MAX == UINT32_MAX && defined(_WIN32))
SC_VM_STATIC_ASSERT(SC_VM_ALIGNOF(ScVideoMetaV1) == 8, "meta alignment");
SC_VM_STATIC_ASSERT(SC_VM_ALIGNOF(ScVideoMetaDecodeV1) == 8, "decode alignment");
#elif UINTPTR_MAX == UINT32_MAX
SC_VM_STATIC_ASSERT(SC_VM_ALIGNOF(ScVideoMetaV1) == 4, "meta alignment");
SC_VM_STATIC_ASSERT(SC_VM_ALIGNOF(ScVideoMetaDecodeV1) == 4, "decode alignment");
#else
#error "unsupported pointer width"
#endif
SC_VM_STATIC_ASSERT(offsetof(ScVideoMetaV1, stream_epoch) == 32, "meta epoch");
SC_VM_STATIC_ASSERT(offsetof(ScVideoMetaDecodeV1, stream_epoch) == 40, "decode epoch");
SC_VM_STATIC_ASSERT(offsetof(ScVideoMetaDecodeV1, reserved) == 48, "decode reserved");

static ScStatus (*const video_meta_encode)(
    const ScVideoMetaV1*, uint8_t*, size_t, size_t*) = sc_video_meta_encode_v1;
static ScStatus (*const video_meta_decode)(
    const uint8_t*, size_t, ScVideoMetaDecodeV1*) = sc_video_meta_decode_v1;

int main(void) {
    return video_meta_encode == NULL || video_meta_decode == NULL;
}
