#include "superconnect_core.h"

#if defined(__cplusplus)
#define SC_UMBRELLA_STATIC_ASSERT(condition, message) static_assert(condition, message)
#else
#define SC_UMBRELLA_STATIC_ASSERT(condition, message) _Static_assert(condition, message)
#endif

SC_UMBRELLA_STATIC_ASSERT(sizeof(ScAdmissionConfigV1) > 0, "admission is visible");
SC_UMBRELLA_STATIC_ASSERT(sizeof(ScAuthPeerIdV1) > 0, "authentication is visible");
SC_UMBRELLA_STATIC_ASSERT(sizeof(ScCapabilityConfigV1) > 0, "capability is visible");
SC_UMBRELLA_STATIC_ASSERT(
    sizeof(ScCapabilityIntentConfigV2) > 0,
    "capability intent v2 is visible"
);
SC_UMBRELLA_STATIC_ASSERT(
    sizeof(ScCollaborationIntentDraftV1) > 0,
    "collaboration intent is visible"
);
SC_UMBRELLA_STATIC_ASSERT(
    sizeof(ScConnectionRecoveryConfigV1) > 0,
    "connection recovery is visible"
);
SC_UMBRELLA_STATIC_ASSERT(
    sizeof(ScInputOwnershipConfigV1) > 0,
    "input ownership is visible"
);
SC_UMBRELLA_STATIC_ASSERT(
    sizeof(ScListenerLifecycleConfigV1) > 0,
    "listener lifecycle is visible"
);
SC_UMBRELLA_STATIC_ASSERT(sizeof(ScMediaLedgerConfigV1) > 0, "media ledger is visible");
SC_UMBRELLA_STATIC_ASSERT(sizeof(ScMediaRecoveryConfigV1) > 0, "media recovery is visible");
SC_UMBRELLA_STATIC_ASSERT(
    sizeof(ScReceiverProgressConfigV1) > 0,
    "receiver progress is visible"
);
SC_UMBRELLA_STATIC_ASSERT(
    sizeof(ScReceiverPresentationConfigV1) > 0,
    "receiver presentation is visible"
);
SC_UMBRELLA_STATIC_ASSERT(sizeof(ScRecordConfigV1) > 0, "record layer is visible");
SC_UMBRELLA_STATIC_ASSERT(sizeof(ScSessionConfigV1) > 0, "session is visible");
SC_UMBRELLA_STATIC_ASSERT(
    sizeof(ScSourceLifecycleConfigV1) > 0,
    "source lifecycle is visible"
);
SC_UMBRELLA_STATIC_ASSERT(sizeof(ScVideoMetaV1) > 0, "video metadata is visible");

int main(void) {
    return 0;
}
