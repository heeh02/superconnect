#include "superconnect_media_ledger.h"

#include <stddef.h>

#if defined(__cplusplus)
#define SC_ML_STATIC_ASSERT(condition, message) static_assert(condition, message)
#define SC_ML_ALIGNOF(type) alignof(type)
#else
#define SC_ML_STATIC_ASSERT(condition, message) _Static_assert(condition, message)
#define SC_ML_ALIGNOF(type) _Alignof(type)
#endif

SC_ML_STATIC_ASSERT(sizeof(ScMediaLedgerConfigV1) == 32, "config size");
SC_ML_STATIC_ASSERT(sizeof(ScMediaLedgerEventV1) == 72, "event size");
SC_ML_STATIC_ASSERT(sizeof(ScMediaLedgerOutcomeV1) == 80, "outcome size");
SC_ML_STATIC_ASSERT(sizeof(ScMediaLedgerSnapshotV1) == 88, "snapshot size");
SC_ML_STATIC_ASSERT(sizeof(ScMediaLedgerPendingFactV1) == 56, "pending fact size");
#if UINTPTR_MAX == UINT64_MAX || (UINTPTR_MAX == UINT32_MAX && defined(_WIN32))
SC_ML_STATIC_ASSERT(SC_ML_ALIGNOF(ScMediaLedgerConfigV1) == 8, "config alignment");
SC_ML_STATIC_ASSERT(SC_ML_ALIGNOF(ScMediaLedgerEventV1) == 8, "event alignment");
SC_ML_STATIC_ASSERT(SC_ML_ALIGNOF(ScMediaLedgerOutcomeV1) == 8, "outcome alignment");
SC_ML_STATIC_ASSERT(SC_ML_ALIGNOF(ScMediaLedgerSnapshotV1) == 8, "snapshot alignment");
SC_ML_STATIC_ASSERT(SC_ML_ALIGNOF(ScMediaLedgerPendingFactV1) == 8, "fact alignment");
#elif UINTPTR_MAX == UINT32_MAX
SC_ML_STATIC_ASSERT(SC_ML_ALIGNOF(ScMediaLedgerConfigV1) == 4, "config alignment");
SC_ML_STATIC_ASSERT(SC_ML_ALIGNOF(ScMediaLedgerEventV1) == 4, "event alignment");
SC_ML_STATIC_ASSERT(SC_ML_ALIGNOF(ScMediaLedgerOutcomeV1) == 4, "outcome alignment");
SC_ML_STATIC_ASSERT(SC_ML_ALIGNOF(ScMediaLedgerSnapshotV1) == 4, "snapshot alignment");
SC_ML_STATIC_ASSERT(SC_ML_ALIGNOF(ScMediaLedgerPendingFactV1) == 4, "fact alignment");
#else
#error "unsupported pointer width"
#endif
SC_ML_STATIC_ASSERT(offsetof(ScMediaLedgerConfigV1, stream_generation) == 16, "config generation");
SC_ML_STATIC_ASSERT(offsetof(ScMediaLedgerEventV1, stream_generation) == 24, "event generation");
SC_ML_STATIC_ASSERT(offsetof(ScMediaLedgerOutcomeV1, token) == 24, "outcome token");
SC_ML_STATIC_ASSERT(offsetof(ScMediaLedgerSnapshotV1, stream_generation) == 24, "snapshot generation");
SC_ML_STATIC_ASSERT(offsetof(ScMediaLedgerPendingFactV1, token) == 16, "fact token");

static ScStatus (*const ledger_new)(const ScMediaLedgerConfigV1*, ScMediaLedgerV1**) =
    sc_media_ledger_new_v1;
static ScStatus (*const ledger_free)(ScMediaLedgerV1*) = sc_media_ledger_free_v1;
static ScStatus (*const ledger_apply)(
    ScMediaLedgerV1*, const ScMediaLedgerEventV1*, ScMediaLedgerOutcomeV1*) =
    sc_media_ledger_apply_v1;
static ScStatus (*const ledger_snapshot)(const ScMediaLedgerV1*, ScMediaLedgerSnapshotV1*) =
    sc_media_ledger_snapshot_v1;
static ScStatus (*const ledger_pending)(
    const ScMediaLedgerV1*, uint64_t, ScMediaLedgerPendingFactV1*) =
    sc_media_ledger_pending_fact_v1;
static ScStatus (*const ledger_dropped)(const ScMediaLedgerV1*, uint32_t, uint64_t*) =
    sc_media_ledger_dropped_for_v1;

int main(void) {
    return ledger_new == NULL || ledger_free == NULL || ledger_apply == NULL
        || ledger_snapshot == NULL || ledger_pending == NULL || ledger_dropped == NULL;
}
