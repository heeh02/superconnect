#include "superconnect_collaboration_intent.h"

#include <stddef.h>

#if defined(__cplusplus)
#define SC_INTENT_STATIC_ASSERT(condition, message) static_assert(condition, message)
#define SC_INTENT_ALIGNOF(type) alignof(type)
#else
#define SC_INTENT_STATIC_ASSERT(condition, message) _Static_assert(condition, message)
#define SC_INTENT_ALIGNOF(type) _Alignof(type)
#endif

SC_INTENT_STATIC_ASSERT(sizeof(ScCollaborationIntentProfileV1) == 24, "profile size");
SC_INTENT_STATIC_ASSERT(sizeof(ScCollaborationIntentDraftV1) == 24, "draft size");
SC_INTENT_STATIC_ASSERT(sizeof(ScCollaborationIntentResolvedV1) == 24, "resolved size");
SC_INTENT_STATIC_ASSERT(sizeof(ScCollaborationIntentErrorV1) == 24, "error size");
SC_INTENT_STATIC_ASSERT(offsetof(ScCollaborationIntentProfileV1, capabilities) == 8, "profile bits");
SC_INTENT_STATIC_ASSERT(offsetof(ScCollaborationIntentProfileV1, reserved) == 16, "profile reserved");
SC_INTENT_STATIC_ASSERT(offsetof(ScCollaborationIntentDraftV1, local_role) == 8, "draft role");
SC_INTENT_STATIC_ASSERT(offsetof(ScCollaborationIntentDraftV1, reserved1) == 16, "draft reserved");
SC_INTENT_STATIC_ASSERT(offsetof(ScCollaborationIntentResolvedV1, topology) == 13, "resolved topology");
SC_INTENT_STATIC_ASSERT(offsetof(ScCollaborationIntentErrorV1, error_type) == 8, "error type");
SC_INTENT_STATIC_ASSERT(offsetof(ScCollaborationIntentErrorV1, reserved1) == 16, "error reserved");

#if UINTPTR_MAX == UINT64_MAX
SC_INTENT_STATIC_ASSERT(SC_INTENT_ALIGNOF(ScCollaborationIntentProfileV1) == 8, "64 profile align");
SC_INTENT_STATIC_ASSERT(SC_INTENT_ALIGNOF(ScCollaborationIntentDraftV1) == 8, "64 draft align");
#elif UINTPTR_MAX == UINT32_MAX && defined(_WIN32)
SC_INTENT_STATIC_ASSERT(SC_INTENT_ALIGNOF(ScCollaborationIntentProfileV1) == 8, "win32 profile align");
SC_INTENT_STATIC_ASSERT(SC_INTENT_ALIGNOF(ScCollaborationIntentDraftV1) == 8, "win32 draft align");
#elif UINTPTR_MAX == UINT32_MAX
SC_INTENT_STATIC_ASSERT(SC_INTENT_ALIGNOF(ScCollaborationIntentProfileV1) == 4, "32 profile align");
SC_INTENT_STATIC_ASSERT(SC_INTENT_ALIGNOF(ScCollaborationIntentDraftV1) == 4, "32 draft align");
#else
#error "unsupported pointer width"
#endif

SC_INTENT_STATIC_ASSERT(SC_COLLABORATION_INTENT_ROLE_SOURCE == 1, "role value");
SC_INTENT_STATIC_ASSERT(SC_COLLABORATION_INTENT_SOURCE_APPLICATION == 4, "source value");
SC_INTENT_STATIC_ASSERT(SC_COLLABORATION_INTENT_AXIS_TOPOLOGY == 6, "axis value");
SC_INTENT_STATIC_ASSERT(
    SC_COLLABORATION_INTENT_BIT_TOPOLOGY_RELAYED == (UINT64_C(1) << 42),
    "bit value"
);

static ScStatus (*const validate_profile)(const ScCollaborationIntentProfileV1*) =
    sc_collaboration_intent_validate_profile_v1;
static ScStatus (*const validate_draft)(const ScCollaborationIntentDraftV1*) =
    sc_collaboration_intent_validate_draft_v1;
static ScStatus (*const resolve_intent)(
    const ScCollaborationIntentProfileV1*,
    const ScCollaborationIntentProfileV1*,
    const ScCollaborationIntentDraftV1*,
    ScCollaborationIntentResolvedV1*,
    ScCollaborationIntentErrorV1*) = sc_collaboration_intent_resolve_v1;
int main(void) {
    return validate_profile == NULL || validate_draft == NULL || resolve_intent == NULL;
}

#undef SC_INTENT_STATIC_ASSERT
#undef SC_INTENT_ALIGNOF
