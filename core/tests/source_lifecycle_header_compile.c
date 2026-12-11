#include "superconnect_source_lifecycle.h"

#include <stddef.h>

#if defined(__cplusplus)
#define SC_SL_STATIC_ASSERT(condition, message) static_assert(condition, message)
#define SC_SL_ALIGNOF(type) alignof(type)
#else
#define SC_SL_STATIC_ASSERT(condition, message) _Static_assert(condition, message)
#define SC_SL_ALIGNOF(type) _Alignof(type)
#endif

SC_SL_STATIC_ASSERT(sizeof(ScSourceLifecycleConfigV1) == 24, "config stable size");
SC_SL_STATIC_ASSERT(sizeof(ScSourceLifecycleEventV1) == 32, "event stable size");
SC_SL_STATIC_ASSERT(sizeof(ScSourceLifecycleEffectV1) == 32, "effect stable size");
SC_SL_STATIC_ASSERT(sizeof(ScSourceLifecycleSnapshotV1) == 40, "snapshot stable size");

#if UINTPTR_MAX == UINT64_MAX
SC_SL_STATIC_ASSERT(SC_SL_ALIGNOF(ScSourceLifecycleConfigV1) == 8, "64-bit config alignment");
SC_SL_STATIC_ASSERT(SC_SL_ALIGNOF(ScSourceLifecycleEventV1) == 8, "64-bit event alignment");
SC_SL_STATIC_ASSERT(SC_SL_ALIGNOF(ScSourceLifecycleEffectV1) == 8, "64-bit effect alignment");
SC_SL_STATIC_ASSERT(SC_SL_ALIGNOF(ScSourceLifecycleSnapshotV1) == 8, "64-bit snapshot alignment");
#elif defined(_WIN32)
SC_SL_STATIC_ASSERT(SC_SL_ALIGNOF(ScSourceLifecycleConfigV1) == 8, "win32 config alignment");
SC_SL_STATIC_ASSERT(SC_SL_ALIGNOF(ScSourceLifecycleEventV1) == 8, "win32 event alignment");
SC_SL_STATIC_ASSERT(SC_SL_ALIGNOF(ScSourceLifecycleEffectV1) == 8, "win32 effect alignment");
SC_SL_STATIC_ASSERT(SC_SL_ALIGNOF(ScSourceLifecycleSnapshotV1) == 8, "win32 snapshot alignment");
#else
SC_SL_STATIC_ASSERT(SC_SL_ALIGNOF(ScSourceLifecycleConfigV1) == 4, "32-bit config alignment");
SC_SL_STATIC_ASSERT(SC_SL_ALIGNOF(ScSourceLifecycleEventV1) == 4, "32-bit event alignment");
SC_SL_STATIC_ASSERT(SC_SL_ALIGNOF(ScSourceLifecycleEffectV1) == 4, "32-bit effect alignment");
SC_SL_STATIC_ASSERT(SC_SL_ALIGNOF(ScSourceLifecycleSnapshotV1) == 4, "32-bit snapshot alignment");
#endif

SC_SL_STATIC_ASSERT(offsetof(ScSourceLifecycleConfigV1, first_generation) == 8, "config generation");
SC_SL_STATIC_ASSERT(offsetof(ScSourceLifecycleEventV1, generation) == 16, "event generation");
SC_SL_STATIC_ASSERT(offsetof(ScSourceLifecycleEffectV1, generation) == 16, "effect generation");
SC_SL_STATIC_ASSERT(offsetof(ScSourceLifecycleSnapshotV1, active_generation) == 16, "snapshot active");

static ScStatus (*const lifecycle_new)(
    const ScSourceLifecycleConfigV1*, ScSourceLifecycleV1**) =
    sc_source_lifecycle_new_v1;
static ScStatus (*const lifecycle_free)(ScSourceLifecycleV1*) =
    sc_source_lifecycle_free_v1;
static ScStatus (*const lifecycle_apply)(
    ScSourceLifecycleV1*,
    const ScSourceLifecycleEventV1*,
    ScSourceLifecycleEffectV1*,
    uint32_t,
    uint32_t*) = sc_source_lifecycle_apply_v1;
static ScStatus (*const lifecycle_accepts_callback)(
    const ScSourceLifecycleV1*, uint64_t, uint32_t*) =
    sc_source_lifecycle_accepts_callback_v1;
static ScStatus (*const lifecycle_snapshot)(
    const ScSourceLifecycleV1*, ScSourceLifecycleSnapshotV1*) =
    sc_source_lifecycle_snapshot_v1;

int main(void) {
    return lifecycle_new == NULL || lifecycle_free == NULL || lifecycle_apply == NULL ||
           lifecycle_accepts_callback == NULL || lifecycle_snapshot == NULL;
}
