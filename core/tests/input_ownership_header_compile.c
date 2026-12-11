#include "superconnect_input_ownership.h"

#include <stddef.h>

#if defined(__cplusplus)
#define SC_IO_STATIC_ASSERT(condition, message) static_assert(condition, message)
#define SC_IO_ALIGNOF(type) alignof(type)
#else
#define SC_IO_STATIC_ASSERT(condition, message) _Static_assert(condition, message)
#define SC_IO_ALIGNOF(type) _Alignof(type)
#endif

SC_IO_STATIC_ASSERT(SC_INPUT_OWNERSHIP_MAX_EFFECTS == 4, "bounded effects");
SC_IO_STATIC_ASSERT(sizeof(ScInputOwnershipConfigV1) == 24, "config stable size");
SC_IO_STATIC_ASSERT(sizeof(ScInputOwnershipEventV1) == 56, "event stable size");
SC_IO_STATIC_ASSERT(sizeof(ScInputOwnershipEffectV1) == 56, "effect stable size");
SC_IO_STATIC_ASSERT(sizeof(ScInputOwnershipSnapshotV1) == 24, "snapshot stable size");
SC_IO_STATIC_ASSERT(sizeof(ScInputResetWireV1) == 88, "input reset wire stable size");
#if UINTPTR_MAX == UINT64_MAX
SC_IO_STATIC_ASSERT(SC_IO_ALIGNOF(ScInputOwnershipConfigV1) == 8, "64-bit config alignment");
SC_IO_STATIC_ASSERT(SC_IO_ALIGNOF(ScInputOwnershipEventV1) == 8, "64-bit event alignment");
SC_IO_STATIC_ASSERT(SC_IO_ALIGNOF(ScInputOwnershipEffectV1) == 8, "64-bit effect alignment");
SC_IO_STATIC_ASSERT(SC_IO_ALIGNOF(ScInputOwnershipSnapshotV1) == 8, "64-bit snapshot alignment");
#elif UINTPTR_MAX == UINT32_MAX && defined(_WIN32)
SC_IO_STATIC_ASSERT(SC_IO_ALIGNOF(ScInputOwnershipConfigV1) == 8, "win32 config alignment");
SC_IO_STATIC_ASSERT(SC_IO_ALIGNOF(ScInputOwnershipEventV1) == 8, "win32 event alignment");
SC_IO_STATIC_ASSERT(SC_IO_ALIGNOF(ScInputOwnershipEffectV1) == 8, "win32 effect alignment");
SC_IO_STATIC_ASSERT(SC_IO_ALIGNOF(ScInputOwnershipSnapshotV1) == 8, "win32 snapshot alignment");
#elif UINTPTR_MAX == UINT32_MAX
SC_IO_STATIC_ASSERT(SC_IO_ALIGNOF(ScInputOwnershipConfigV1) == 4, "32-bit config alignment");
SC_IO_STATIC_ASSERT(SC_IO_ALIGNOF(ScInputOwnershipEventV1) == 4, "32-bit event alignment");
SC_IO_STATIC_ASSERT(SC_IO_ALIGNOF(ScInputOwnershipEffectV1) == 4, "32-bit effect alignment");
SC_IO_STATIC_ASSERT(SC_IO_ALIGNOF(ScInputOwnershipSnapshotV1) == 4, "32-bit snapshot alignment");
#else
#error "unsupported pointer width"
#endif
SC_IO_STATIC_ASSERT(offsetof(ScInputOwnershipConfigV1, first_action_id) == 8, "config id");
SC_IO_STATIC_ASSERT(offsetof(ScInputOwnershipEventV1, generation) == 16, "event generation");
SC_IO_STATIC_ASSERT(offsetof(ScInputOwnershipEventV1, sequence) == 24, "event sequence");
SC_IO_STATIC_ASSERT(
    offsetof(ScInputOwnershipEventV1, driver_operation_id) == 32,
    "event driver operation"
);
SC_IO_STATIC_ASSERT(offsetof(ScInputOwnershipEventV1, remote_reset_id) == 40, "event reset");
SC_IO_STATIC_ASSERT(
    offsetof(ScInputOwnershipSnapshotV1, active_generation) == 16,
    "snapshot generation"
);

static ScStatus (*const ownership_new)(
    const ScInputOwnershipConfigV1*, ScInputOwnershipV1**) = sc_input_ownership_new_v1;
static ScStatus (*const ownership_free)(ScInputOwnershipV1*) = sc_input_ownership_free_v1;
static ScStatus (*const ownership_apply)(
    ScInputOwnershipV1*,
    const ScInputOwnershipEventV1*,
    ScInputOwnershipEffectV1*,
    uint32_t,
    uint32_t*) = sc_input_ownership_apply_v1;
static ScStatus (*const ownership_snapshot)(
    const ScInputOwnershipV1*, ScInputOwnershipSnapshotV1*) = sc_input_ownership_snapshot_v1;
static ScStatus (*const input_reset_encode)(
    const ScInputResetWireV1*, uint8_t*, size_t, size_t*) = sc_input_reset_wire_encode_v1;
static ScStatus (*const input_reset_decode)(
    const uint8_t*, size_t, ScInputResetWireV1*) = sc_input_reset_wire_decode_v1;

int main(void) {
    return ownership_new == NULL || ownership_free == NULL || ownership_apply == NULL
        || ownership_snapshot == NULL || input_reset_encode == NULL || input_reset_decode == NULL;
}
