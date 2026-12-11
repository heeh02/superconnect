#include "superconnect_listener_lifecycle.h"

#include <stddef.h>

#if defined(__cplusplus)
#define SC_LL_STATIC_ASSERT(condition, message) static_assert(condition, message)
#define SC_LL_ALIGNOF(type) alignof(type)
#else
#define SC_LL_STATIC_ASSERT(condition, message) _Static_assert(condition, message)
#define SC_LL_ALIGNOF(type) _Alignof(type)
#endif

SC_LL_STATIC_ASSERT(sizeof(ScListenerLifecycleConfigV1) == 96, "config stable size");
SC_LL_STATIC_ASSERT(sizeof(ScListenerLifecycleEventV1) == 48, "event stable size");
SC_LL_STATIC_ASSERT(sizeof(ScListenerLifecycleEffectV1) == 64, "effect stable size");
SC_LL_STATIC_ASSERT(sizeof(ScListenerLifecycleSnapshotV1) == 96, "snapshot stable size");

#if UINTPTR_MAX == UINT64_MAX
SC_LL_STATIC_ASSERT(SC_LL_ALIGNOF(ScListenerLifecycleConfigV1) == 8, "64-bit config alignment");
SC_LL_STATIC_ASSERT(SC_LL_ALIGNOF(ScListenerLifecycleEventV1) == 8, "64-bit event alignment");
SC_LL_STATIC_ASSERT(SC_LL_ALIGNOF(ScListenerLifecycleEffectV1) == 8, "64-bit effect alignment");
SC_LL_STATIC_ASSERT(SC_LL_ALIGNOF(ScListenerLifecycleSnapshotV1) == 8, "64-bit snapshot alignment");
#elif defined(_WIN32)
SC_LL_STATIC_ASSERT(SC_LL_ALIGNOF(ScListenerLifecycleConfigV1) == 8, "win32 config alignment");
SC_LL_STATIC_ASSERT(SC_LL_ALIGNOF(ScListenerLifecycleEventV1) == 8, "win32 event alignment");
SC_LL_STATIC_ASSERT(SC_LL_ALIGNOF(ScListenerLifecycleEffectV1) == 8, "win32 effect alignment");
SC_LL_STATIC_ASSERT(SC_LL_ALIGNOF(ScListenerLifecycleSnapshotV1) == 8, "win32 snapshot alignment");
#else
SC_LL_STATIC_ASSERT(SC_LL_ALIGNOF(ScListenerLifecycleConfigV1) == 4, "32-bit config alignment");
SC_LL_STATIC_ASSERT(SC_LL_ALIGNOF(ScListenerLifecycleEventV1) == 4, "32-bit event alignment");
SC_LL_STATIC_ASSERT(SC_LL_ALIGNOF(ScListenerLifecycleEffectV1) == 4, "32-bit effect alignment");
SC_LL_STATIC_ASSERT(SC_LL_ALIGNOF(ScListenerLifecycleSnapshotV1) == 4, "32-bit snapshot alignment");
#endif

SC_LL_STATIC_ASSERT(offsetof(ScListenerLifecycleConfigV1, retry_delays_ms) == 24, "config delays");
SC_LL_STATIC_ASSERT(offsetof(ScListenerLifecycleEventV1, endpoint_generation) == 16, "event endpoint");
SC_LL_STATIC_ASSERT(offsetof(ScListenerLifecycleEffectV1, endpoint_generation) == 24, "effect endpoint");
SC_LL_STATIC_ASSERT(offsetof(ScListenerLifecycleSnapshotV1, wired_attempt_id) == 40, "snapshot attempt");
SC_LL_STATIC_ASSERT(offsetof(ScListenerLifecycleSnapshotV1, next_operation_id) == 80, "snapshot next id");

static ScStatus (*const lifecycle_new)(
    const ScListenerLifecycleConfigV1*, ScListenerLifecycleV1**) =
    sc_listener_lifecycle_new_v1;
static ScStatus (*const lifecycle_free)(ScListenerLifecycleV1*) =
    sc_listener_lifecycle_free_v1;
static ScStatus (*const lifecycle_apply)(
    ScListenerLifecycleV1*,
    const ScListenerLifecycleEventV1*,
    ScListenerLifecycleEffectV1*,
    uint32_t,
    uint32_t*) = sc_listener_lifecycle_apply_v1;
static ScStatus (*const lifecycle_snapshot)(
    const ScListenerLifecycleV1*, ScListenerLifecycleSnapshotV1*) =
    sc_listener_lifecycle_snapshot_v1;

int main(void) {
    return lifecycle_new == NULL || lifecycle_free == NULL || lifecycle_apply == NULL ||
           lifecycle_snapshot == NULL;
}
