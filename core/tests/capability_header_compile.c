#include "superconnect_capability.h"

#include <stddef.h>

#if defined(__cplusplus)
#define SC_CAPABILITY_STATIC_ASSERT(condition, message) static_assert(condition, message)
#define SC_CAPABILITY_ALIGNOF(type) alignof(type)
#else
#define SC_CAPABILITY_STATIC_ASSERT(condition, message) _Static_assert(condition, message)
#define SC_CAPABILITY_ALIGNOF(type) _Alignof(type)
#endif

SC_CAPABILITY_STATIC_ASSERT(SC_CAPABILITY_MAX_EFFECTS_V1 == 3, "bounded effect array");
SC_CAPABILITY_STATIC_ASSERT(SC_CAPABILITY_ID_MEDIA_HOST == 0, "media host bit identity");
SC_CAPABILITY_STATIC_ASSERT(SC_CAPABILITY_ID_MEDIA_RECEIVER == 1, "receiver bit identity");
SC_CAPABILITY_STATIC_ASSERT(SC_CAPABILITY_ID_PROJECTION_EXTEND == 8, "extend bit identity");
SC_CAPABILITY_STATIC_ASSERT(SC_CAPABILITY_ID_PROJECTION_MIRROR == 9, "mirror bit identity");
SC_CAPABILITY_STATIC_ASSERT(SC_CAPABILITY_ID_PROJECTION_PRIMARY == 10, "primary bit identity");
SC_CAPABILITY_STATIC_ASSERT(SC_CAPABILITY_ID_TRANSPORT_TCP == 16, "TCP bit identity");
SC_CAPABILITY_STATIC_ASSERT(sizeof(ScCapabilityConfigV1) == 40, "config stable size");
SC_CAPABILITY_STATIC_ASSERT(offsetof(ScCapabilityConfigV1, struct_size) == 0, "config prefix");
SC_CAPABILITY_STATIC_ASSERT(offsetof(ScCapabilityConfigV1, api_version) == 4, "config version");
SC_CAPABILITY_STATIC_ASSERT(offsetof(ScCapabilityConfigV1, generation) == 8, "config generation");
SC_CAPABILITY_STATIC_ASSERT(
    offsetof(ScCapabilityConfigV1, authorized_capabilities) == 16,
    "config capabilities"
);
SC_CAPABILITY_STATIC_ASSERT(offsetof(ScCapabilityConfigV1, side) == 24, "config side");
SC_CAPABILITY_STATIC_ASSERT(offsetof(ScCapabilityConfigV1, reserved1) == 32, "config reserved");

SC_CAPABILITY_STATIC_ASSERT(sizeof(ScCapabilityEventV1) == 40, "event stable size");
SC_CAPABILITY_STATIC_ASSERT(offsetof(ScCapabilityEventV1, struct_size) == 0, "event prefix");
SC_CAPABILITY_STATIC_ASSERT(offsetof(ScCapabilityEventV1, generation) == 8, "event generation");
SC_CAPABILITY_STATIC_ASSERT(offsetof(ScCapabilityEventV1, capabilities) == 16, "event caps");
SC_CAPABILITY_STATIC_ASSERT(
    offsetof(ScCapabilityEventV1, negotiation_version) == 24,
    "event protocol version"
);
SC_CAPABILITY_STATIC_ASSERT(offsetof(ScCapabilityEventV1, event_type) == 26, "event type");
SC_CAPABILITY_STATIC_ASSERT(offsetof(ScCapabilityEventV1, reserved) == 32, "event reserved");

SC_CAPABILITY_STATIC_ASSERT(sizeof(ScCapabilityEffectV1) == 64, "effect stable size");
SC_CAPABILITY_STATIC_ASSERT(offsetof(ScCapabilityEffectV1, struct_size) == 0, "effect prefix");
SC_CAPABILITY_STATIC_ASSERT(offsetof(ScCapabilityEffectV1, generation) == 8, "effect generation");
SC_CAPABILITY_STATIC_ASSERT(
    offsetof(ScCapabilityEffectV1, expected_generation) == 24,
    "effect expected generation"
);
SC_CAPABILITY_STATIC_ASSERT(offsetof(ScCapabilityEffectV1, effect_type) == 46, "effect type");
SC_CAPABILITY_STATIC_ASSERT(offsetof(ScCapabilityEffectV1, reserved) == 60, "effect reserved");

SC_CAPABILITY_STATIC_ASSERT(sizeof(ScCapabilitySnapshotV1) == 48, "snapshot stable size");
SC_CAPABILITY_STATIC_ASSERT(offsetof(ScCapabilitySnapshotV1, struct_size) == 0, "snapshot prefix");
SC_CAPABILITY_STATIC_ASSERT(offsetof(ScCapabilitySnapshotV1, generation) == 8, "snapshot generation");
SC_CAPABILITY_STATIC_ASSERT(
    offsetof(ScCapabilitySnapshotV1, authorized_capabilities) == 16,
    "snapshot capabilities"
);
SC_CAPABILITY_STATIC_ASSERT(offsetof(ScCapabilitySnapshotV1, side) == 24, "snapshot side");
SC_CAPABILITY_STATIC_ASSERT(offsetof(ScCapabilitySnapshotV1, reserved1) == 40, "snapshot reserved");

#if UINTPTR_MAX == UINT64_MAX
SC_CAPABILITY_STATIC_ASSERT(SC_CAPABILITY_ALIGNOF(ScCapabilityConfigV1) == 8, "64-bit config alignment");
SC_CAPABILITY_STATIC_ASSERT(SC_CAPABILITY_ALIGNOF(ScCapabilityEventV1) == 8, "64-bit event alignment");
SC_CAPABILITY_STATIC_ASSERT(SC_CAPABILITY_ALIGNOF(ScCapabilityEffectV1) == 8, "64-bit effect alignment");
SC_CAPABILITY_STATIC_ASSERT(SC_CAPABILITY_ALIGNOF(ScCapabilitySnapshotV1) == 8, "64-bit snapshot alignment");
#elif UINTPTR_MAX == UINT32_MAX && defined(_WIN32)
SC_CAPABILITY_STATIC_ASSERT(SC_CAPABILITY_ALIGNOF(ScCapabilityConfigV1) == 8, "win32 config alignment");
SC_CAPABILITY_STATIC_ASSERT(SC_CAPABILITY_ALIGNOF(ScCapabilityEventV1) == 8, "win32 event alignment");
SC_CAPABILITY_STATIC_ASSERT(SC_CAPABILITY_ALIGNOF(ScCapabilityEffectV1) == 8, "win32 effect alignment");
SC_CAPABILITY_STATIC_ASSERT(SC_CAPABILITY_ALIGNOF(ScCapabilitySnapshotV1) == 8, "win32 snapshot alignment");
#elif UINTPTR_MAX == UINT32_MAX
SC_CAPABILITY_STATIC_ASSERT(SC_CAPABILITY_ALIGNOF(ScCapabilityConfigV1) == 4, "32-bit config alignment");
SC_CAPABILITY_STATIC_ASSERT(SC_CAPABILITY_ALIGNOF(ScCapabilityEventV1) == 4, "32-bit event alignment");
SC_CAPABILITY_STATIC_ASSERT(SC_CAPABILITY_ALIGNOF(ScCapabilityEffectV1) == 4, "32-bit effect alignment");
SC_CAPABILITY_STATIC_ASSERT(SC_CAPABILITY_ALIGNOF(ScCapabilitySnapshotV1) == 4, "32-bit snapshot alignment");
#else
#error "unsupported pointer width"
#endif

static ScStatus (*const capability_new_v1)(
    const ScCapabilityConfigV1*, ScCapabilityNegotiationV1**) =
    sc_capability_negotiation_new_v1;
static ScStatus (*const capability_free_v1)(ScCapabilityNegotiationV1*) =
    sc_capability_negotiation_free_v1;
static ScStatus (*const capability_apply_v1)(
    ScCapabilityNegotiationV1*,
    const ScCapabilityEventV1*,
    ScCapabilityEffectV1*,
    size_t,
    size_t*) = sc_capability_negotiation_apply_v1;
static ScStatus (*const capability_snapshot_v1)(
    const ScCapabilityNegotiationV1*, ScCapabilitySnapshotV1*) =
    sc_capability_negotiation_snapshot_v1;
static ScStatus (*const capability_wire_encode_v1)(
    const ScCapabilityEventV1*, uint8_t*, size_t, size_t*) =
    sc_capability_wire_encode_v1;
static ScStatus (*const capability_wire_decode_v1)(
    const uint8_t*, size_t, ScCapabilityEventV1*) =
    sc_capability_wire_decode_v1;

int main(void) {
    return capability_new_v1 == NULL || capability_free_v1 == NULL
        || capability_apply_v1 == NULL || capability_snapshot_v1 == NULL
        || capability_wire_encode_v1 == NULL || capability_wire_decode_v1 == NULL;
}

#undef SC_CAPABILITY_STATIC_ASSERT
#undef SC_CAPABILITY_ALIGNOF
