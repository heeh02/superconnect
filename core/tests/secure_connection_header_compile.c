#include "superconnect_secure_connection.h"

#include <stddef.h>

#if defined(__cplusplus)
#define SC_SECURE_STATIC_ASSERT(condition, message) static_assert(condition, message)
#else
#define SC_SECURE_STATIC_ASSERT(condition, message) _Static_assert(condition, message)
#endif

SC_SECURE_STATIC_ASSERT(SC_SECURE_CONNECTION_MAX_EFFECTS_V1 == 10, "effect bound");
SC_SECURE_STATIC_ASSERT(SC_SECURE_CONNECTION_MAX_INBOUND_FRAMES_V1 == 1, "inbound bound");
SC_SECURE_STATIC_ASSERT(sizeof(ScSecureConnectionConfigV1) == 224, "config size");
SC_SECURE_STATIC_ASSERT(offsetof(ScSecureConnectionConfigV1, session) == 8, "session offset");
SC_SECURE_STATIC_ASSERT(offsetof(ScSecureConnectionConfigV1, reserved1) == 216, "config tail");
SC_SECURE_STATIC_ASSERT(sizeof(ScSecureRecordMaterialV1) == 136, "material size");
SC_SECURE_STATIC_ASSERT(offsetof(ScSecureRecordMaterialV1, pair_secret) == 32, "secret offset");
SC_SECURE_STATIC_ASSERT(offsetof(ScSecureRecordMaterialV1, reserved1) == 128, "material tail");
SC_SECURE_STATIC_ASSERT(sizeof(ScSecureConnectionEffectV1) == 328, "effect size");
SC_SECURE_STATIC_ASSERT(offsetof(ScSecureConnectionEffectV1, session_effect) == 32, "effect payload");
SC_SECURE_STATIC_ASSERT(offsetof(ScSecureConnectionEffectV1, reserved2) == 320, "effect tail");
SC_SECURE_STATIC_ASSERT(sizeof(ScSecureConnectionSnapshotV1) == 64, "snapshot size");
SC_SECURE_STATIC_ASSERT(offsetof(ScSecureConnectionSnapshotV1, record_phase) == 20, "record phase");
SC_SECURE_STATIC_ASSERT(offsetof(ScSecureConnectionSnapshotV1, reserved1) == 56, "snapshot tail");

#if UINTPTR_MAX == UINT64_MAX
SC_SECURE_STATIC_ASSERT(sizeof(ScSecureInboundViewV1) == 112, "inbound view size");
SC_SECURE_STATIC_ASSERT(offsetof(ScSecureInboundViewV1, payload) == 16, "payload offset");
SC_SECURE_STATIC_ASSERT(offsetof(ScSecureInboundViewV1, control) == 40, "control offset");
#elif UINTPTR_MAX == UINT32_MAX
SC_SECURE_STATIC_ASSERT(sizeof(ScSecureInboundViewV1) == 104, "inbound view size");
SC_SECURE_STATIC_ASSERT(offsetof(ScSecureInboundViewV1, payload) == 16, "payload offset");
SC_SECURE_STATIC_ASSERT(offsetof(ScSecureInboundViewV1, control) == 32, "control offset");
#else
#error "unsupported pointer width"
#endif

static ScStatus (*const connection_new)(
    const ScSecureConnectionConfigV1*, ScSecureConnectionV1**) = sc_secure_connection_new_v1;
static ScStatus (*const connection_free)(ScSecureConnectionV1*) = sc_secure_connection_free_v1;
static ScStatus (*const observe_record)(ScSecureConnectionV1*, uint64_t, uint16_t) =
    sc_secure_connection_observe_record_version_v1;
static ScStatus (*const apply_session)(ScSecureConnectionV1*, const ScSessionEventV1*) =
    sc_secure_connection_apply_session_v1;
static ScStatus (*const material_prepared)(
    ScSecureConnectionV1*, const ScSecureRecordMaterialV1*) =
    sc_secure_connection_record_material_prepared_v1;
static ScStatus (*const records_activated)(ScSecureConnectionV1*, uint64_t, uint64_t, uint8_t) =
    sc_secure_connection_records_activated_v1;
static ScStatus (*const pop_effect)(ScSecureConnectionV1*, ScSecureConnectionEffectV1*) =
    sc_secure_connection_pop_effect_v1;
static ScStatus (*const snapshot)(const ScSecureConnectionV1*, ScSecureConnectionSnapshotV1*) =
    sc_secure_connection_snapshot_v1;
static ScStatus (*const seal_frame)(
    ScSecureConnectionV1*, uint8_t, uint8_t, const uint8_t*, size_t,
    uint8_t*, size_t, size_t*) = sc_secure_connection_seal_frame_v1;
static ScStatus (*const push)(ScSecureConnectionV1*, const uint8_t*, size_t) =
    sc_secure_connection_push_v1;
static ScStatus (*const next_inbound)(ScSecureConnectionV1*, ScSecureInboundViewV1*) =
    sc_secure_connection_next_inbound_v1;
static ScStatus (*const consume_inbound)(ScSecureConnectionV1*, uint64_t) =
    sc_secure_connection_consume_inbound_v1;

int main(void) {
    return connection_new == NULL || connection_free == NULL || observe_record == NULL
        || apply_session == NULL || material_prepared == NULL || records_activated == NULL
        || pop_effect == NULL || snapshot == NULL || seal_frame == NULL || push == NULL
        || next_inbound == NULL || consume_inbound == NULL;
}

#undef SC_SECURE_STATIC_ASSERT
