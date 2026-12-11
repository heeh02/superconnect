#include "superconnect_connection_recovery.h"

#include <stddef.h>

#if defined(__cplusplus)
#define SC_CR_STATIC_ASSERT(condition, message) static_assert(condition, message)
#define SC_CR_ALIGNOF(type) alignof(type)
#else
#define SC_CR_STATIC_ASSERT(condition, message) _Static_assert(condition, message)
#define SC_CR_ALIGNOF(type) _Alignof(type)
#endif

SC_CR_STATIC_ASSERT(sizeof(ScConnectionRecoveryConfigV1) == 96, "config stable size");
SC_CR_STATIC_ASSERT(sizeof(ScConnectionRecoveryEventV1) == 64, "event stable size");
SC_CR_STATIC_ASSERT(sizeof(ScConnectionRecoveryEffectV1) == 72, "effect stable size");
SC_CR_STATIC_ASSERT(sizeof(ScConnectionRecoverySnapshotV1) == 80, "snapshot stable size");
#if UINTPTR_MAX == UINT64_MAX
SC_CR_STATIC_ASSERT(SC_CR_ALIGNOF(ScConnectionRecoveryConfigV1) == 8, "64-bit config alignment");
SC_CR_STATIC_ASSERT(SC_CR_ALIGNOF(ScConnectionRecoveryEventV1) == 8, "64-bit event alignment");
SC_CR_STATIC_ASSERT(SC_CR_ALIGNOF(ScConnectionRecoveryEffectV1) == 8, "64-bit effect alignment");
SC_CR_STATIC_ASSERT(SC_CR_ALIGNOF(ScConnectionRecoverySnapshotV1) == 8, "64-bit snapshot alignment");
#elif UINTPTR_MAX == UINT32_MAX && defined(_WIN32)
SC_CR_STATIC_ASSERT(SC_CR_ALIGNOF(ScConnectionRecoveryConfigV1) == 8, "win32 config alignment");
SC_CR_STATIC_ASSERT(SC_CR_ALIGNOF(ScConnectionRecoveryEventV1) == 8, "win32 event alignment");
SC_CR_STATIC_ASSERT(SC_CR_ALIGNOF(ScConnectionRecoveryEffectV1) == 8, "win32 effect alignment");
SC_CR_STATIC_ASSERT(SC_CR_ALIGNOF(ScConnectionRecoverySnapshotV1) == 8, "win32 snapshot alignment");
#elif UINTPTR_MAX == UINT32_MAX
SC_CR_STATIC_ASSERT(SC_CR_ALIGNOF(ScConnectionRecoveryConfigV1) == 4, "32-bit config alignment");
SC_CR_STATIC_ASSERT(SC_CR_ALIGNOF(ScConnectionRecoveryEventV1) == 4, "32-bit event alignment");
SC_CR_STATIC_ASSERT(SC_CR_ALIGNOF(ScConnectionRecoveryEffectV1) == 4, "32-bit effect alignment");
SC_CR_STATIC_ASSERT(SC_CR_ALIGNOF(ScConnectionRecoverySnapshotV1) == 4, "32-bit snapshot alignment");
#else
#error "unsupported pointer width"
#endif
SC_CR_STATIC_ASSERT(offsetof(ScConnectionRecoveryConfigV1, retry_delays_ms) == 32, "config delays");
SC_CR_STATIC_ASSERT(offsetof(ScConnectionRecoveryEventV1, generation) == 16, "event generation");
SC_CR_STATIC_ASSERT(offsetof(ScConnectionRecoveryEffectV1, delay_ms) == 56, "effect delay");
SC_CR_STATIC_ASSERT(offsetof(ScConnectionRecoverySnapshotV1, backoff_step) == 72, "snapshot step");

static ScStatus (*const recovery_new)(
    const ScConnectionRecoveryConfigV1*, ScConnectionRecoveryV1**) =
    sc_connection_recovery_new_v1;
static ScStatus (*const recovery_free)(ScConnectionRecoveryV1*) =
    sc_connection_recovery_free_v1;
static ScStatus (*const recovery_apply)(
    ScConnectionRecoveryV1*,
    const ScConnectionRecoveryEventV1*,
    ScConnectionRecoveryEffectV1*,
    uint32_t,
    uint32_t*) = sc_connection_recovery_apply_v1;
static ScStatus (*const recovery_snapshot)(
    const ScConnectionRecoveryV1*, ScConnectionRecoverySnapshotV1*) =
    sc_connection_recovery_snapshot_v1;

int main(void) {
    return recovery_new == NULL || recovery_free == NULL || recovery_apply == NULL
        || recovery_snapshot == NULL;
}
