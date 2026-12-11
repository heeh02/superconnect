#include "superconnect_receiver_presentation.h"

#include <stddef.h>

#if defined(__cplusplus)
#define SC_RP_STATIC_ASSERT(condition, message) static_assert(condition, message)
#define SC_RP_ALIGNOF(type) alignof(type)
#else
#define SC_RP_STATIC_ASSERT(condition, message) _Static_assert(condition, message)
#define SC_RP_ALIGNOF(type) _Alignof(type)
#endif

SC_RP_STATIC_ASSERT(sizeof(ScReceiverPresentationConfigV1) == 24, "config stable size");
SC_RP_STATIC_ASSERT(sizeof(ScReceiverPresentationEventV1) == 64, "event stable size");
SC_RP_STATIC_ASSERT(sizeof(ScReceiverPresentationSnapshotV1) == 112, "snapshot stable size");
SC_RP_STATIC_ASSERT(sizeof(ScReceiverPresentationUpdateV1) == 136, "update stable size");
SC_RP_STATIC_ASSERT(offsetof(ScReceiverPresentationEventV1, generation) == 32, "event generation");
SC_RP_STATIC_ASSERT(offsetof(ScReceiverPresentationSnapshotV1, generation) == 56, "snapshot generation");
SC_RP_STATIC_ASSERT(offsetof(ScReceiverPresentationUpdateV1, snapshot) == 24, "update snapshot");

#if UINTPTR_MAX == UINT64_MAX || defined(_WIN32)
SC_RP_STATIC_ASSERT(SC_RP_ALIGNOF(ScReceiverPresentationEventV1) == 8, "event alignment");
#else
SC_RP_STATIC_ASSERT(SC_RP_ALIGNOF(ScReceiverPresentationEventV1) == 4, "event alignment");
#endif

static ScStatus (*const presentation_new)(
    const ScReceiverPresentationConfigV1*, ScReceiverPresentationV1**) =
    sc_receiver_presentation_new_v1;
static ScStatus (*const presentation_free)(ScReceiverPresentationV1*) =
    sc_receiver_presentation_free_v1;
static ScStatus (*const presentation_apply)(
    ScReceiverPresentationV1*,
    const ScReceiverPresentationEventV1*,
    ScReceiverPresentationUpdateV1*) = sc_receiver_presentation_apply_v1;
static ScStatus (*const presentation_snapshot)(
    const ScReceiverPresentationV1*, ScReceiverPresentationSnapshotV1*) =
    sc_receiver_presentation_snapshot_v1;

int main(void) {
    return presentation_new == NULL || presentation_free == NULL ||
           presentation_apply == NULL || presentation_snapshot == NULL;
}
