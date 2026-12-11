#include "superconnect_admission.h"

#include <stddef.h>

#if defined(__cplusplus)
#define SC_ADMISSION_STATIC_ASSERT(condition, message) static_assert(condition, message)
#define SC_ADMISSION_ALIGNOF(type) alignof(type)
#else
#define SC_ADMISSION_STATIC_ASSERT(condition, message) _Static_assert(condition, message)
#define SC_ADMISSION_ALIGNOF(type) _Alignof(type)
#endif

SC_ADMISSION_STATIC_ASSERT(sizeof(ScAdmissionConfigV1) == 16, "admission config size");
SC_ADMISSION_STATIC_ASSERT(offsetof(ScAdmissionConfigV1, struct_size) == 0, "config prefix");
SC_ADMISSION_STATIC_ASSERT(offsetof(ScAdmissionConfigV1, api_version) == 4, "config version");
SC_ADMISSION_STATIC_ASSERT(offsetof(ScAdmissionConfigV1, max_pending) == 8, "config capacity");

SC_ADMISSION_STATIC_ASSERT(sizeof(ScAdmissionEventV1) == 32, "admission event size");
SC_ADMISSION_STATIC_ASSERT(offsetof(ScAdmissionEventV1, kind) == 8, "event kind");
SC_ADMISSION_STATIC_ASSERT(offsetof(ScAdmissionEventV1, owner) == 16, "event owner");
SC_ADMISSION_STATIC_ASSERT(offsetof(ScAdmissionEventV1, token) == 24, "event token");

SC_ADMISSION_STATIC_ASSERT(sizeof(ScAdmissionEffectV1) == 40, "admission effect size");
SC_ADMISSION_STATIC_ASSERT(offsetof(ScAdmissionEffectV1, kind) == 8, "effect kind");
SC_ADMISSION_STATIC_ASSERT(offsetof(ScAdmissionEffectV1, timer_kind) == 12, "timer kind");
SC_ADMISSION_STATIC_ASSERT(offsetof(ScAdmissionEffectV1, owner) == 16, "effect owner");
SC_ADMISSION_STATIC_ASSERT(offsetof(ScAdmissionEffectV1, token) == 24, "effect token");
SC_ADMISSION_STATIC_ASSERT(offsetof(ScAdmissionEffectV1, timeout_ms) == 32, "effect timeout");

SC_ADMISSION_STATIC_ASSERT(sizeof(ScAdmissionSnapshotV1) == 32, "admission snapshot size");
SC_ADMISSION_STATIC_ASSERT(offsetof(ScAdmissionSnapshotV1, active_owner) == 8, "active owner");
SC_ADMISSION_STATIC_ASSERT(offsetof(ScAdmissionSnapshotV1, pending_count) == 16, "pending count");
SC_ADMISSION_STATIC_ASSERT(offsetof(ScAdmissionSnapshotV1, max_pending) == 20, "max pending");

SC_ADMISSION_STATIC_ASSERT(SC_ADMISSION_EVENT_ACCEPTED == 1, "accepted event value");
SC_ADMISSION_STATIC_ASSERT(SC_ADMISSION_EVENT_CLOSED == 5, "closed event value");
SC_ADMISSION_STATIC_ASSERT(SC_ADMISSION_EFFECT_ARM_TIMER == 1, "arm effect value");
SC_ADMISSION_STATIC_ASSERT(SC_ADMISSION_EFFECT_ACTIVE_RELEASED == 8, "released effect value");
SC_ADMISSION_STATIC_ASSERT(SC_ADMISSION_TIMER_PAIRING == 2, "pairing timer value");
SC_ADMISSION_STATIC_ASSERT(SC_ADMISSION_ALIGNOF(ScAdmissionEffectV1) >= 4, "effect alignment");

static ScStatus (*const admission_new_v1)(
    const ScAdmissionConfigV1*, ScAdmissionV1**) = sc_admission_new_v1;
static ScStatus (*const admission_free_v1)(ScAdmissionV1*) = sc_admission_free_v1;
static ScStatus (*const admission_apply_v1)(
    ScAdmissionV1*,
    const ScAdmissionEventV1*,
    ScAdmissionEffectV1*,
    size_t,
    size_t,
    size_t*,
    size_t*) = sc_admission_apply_v1;
static ScStatus (*const admission_snapshot_v1)(
    const ScAdmissionV1*, ScAdmissionSnapshotV1*) = sc_admission_snapshot_v1;

int main(void) {
    return admission_new_v1 == NULL || admission_free_v1 == NULL
        || admission_apply_v1 == NULL || admission_snapshot_v1 == NULL;
}
