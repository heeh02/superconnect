#include "superconnect_capability_intent_v2.h"

#if defined(__cplusplus)
#define SC_INTENT_V2_ASSERT(condition, message) static_assert(condition, message)
#else
#define SC_INTENT_V2_ASSERT(condition, message) _Static_assert(condition, message)
#endif

SC_INTENT_V2_ASSERT(sizeof(ScCapabilityIntentConfigV2) == 48, "config layout");
SC_INTENT_V2_ASSERT(sizeof(ScCapabilityIntentEventV2) == 40, "event layout");
SC_INTENT_V2_ASSERT(sizeof(ScCapabilityIntentProfileV2) == 32, "profile layout");
SC_INTENT_V2_ASSERT(sizeof(ScCapabilityIntentEffectV2) == 72, "effect layout");
SC_INTENT_V2_ASSERT(sizeof(ScCapabilityIntentSnapshotV2) == 64, "snapshot layout");
SC_INTENT_V2_ASSERT(offsetof(ScCapabilityIntentConfigV2, generation) == 8, "generation offset");
SC_INTENT_V2_ASSERT(offsetof(ScCapabilityIntentConfigV2, side) == 32, "side offset");
SC_INTENT_V2_ASSERT(offsetof(ScCapabilityIntentEventV2, negotiation_version) == 16, "version offset");
SC_INTENT_V2_ASSERT(offsetof(ScCapabilityIntentProfileV2, capabilities) == 16, "profile bits");
SC_INTENT_V2_ASSERT(offsetof(ScCapabilityIntentProfileV2, sender_role) == 24, "profile role");
SC_INTENT_V2_ASSERT(offsetof(ScCapabilityIntentEffectV2, effect_type) == 38, "effect offset");
SC_INTENT_V2_ASSERT(offsetof(ScCapabilityIntentEffectV2, reserved2) == 64, "effect tail");
SC_INTENT_V2_ASSERT(offsetof(ScCapabilityIntentSnapshotV2, reserved1) == 56, "snapshot tail");

static ScStatus (*const capability_intent_new_v2)(
    const ScCapabilityIntentConfigV2*, ScCapabilityIntentNegotiationV2**) =
    sc_capability_intent_negotiation_new_v2;
static ScStatus (*const capability_intent_free_v2)(ScCapabilityIntentNegotiationV2*) =
    sc_capability_intent_negotiation_free_v2;
static ScStatus (*const capability_intent_apply_v2)(
    ScCapabilityIntentNegotiationV2*, const ScCapabilityIntentEventV2*,
    ScCapabilityIntentEffectV2*, size_t, size_t*) =
    sc_capability_intent_negotiation_apply_v2;
static ScStatus (*const capability_intent_snapshot_v2)(
    const ScCapabilityIntentNegotiationV2*, ScCapabilityIntentSnapshotV2*) =
    sc_capability_intent_negotiation_snapshot_v2;
static ScStatus (*const capability_intent_wire_encode_v2)(
    const ScCapabilityIntentEventV2*, uint8_t*, size_t, size_t*) =
    sc_capability_intent_wire_encode_v2;
static ScStatus (*const capability_intent_wire_decode_v2)(
    const uint8_t*, size_t, ScCapabilityIntentEventV2*) =
    sc_capability_intent_wire_decode_v2;
static ScStatus (*const capability_intent_profile_wire_encode_v2)(
    const ScCapabilityIntentProfileV2*, uint8_t*, size_t, size_t*) =
    sc_capability_intent_profile_wire_encode_v2;
static ScStatus (*const capability_intent_profile_wire_decode_v2)(
    const uint8_t*, size_t, ScCapabilityIntentProfileV2*) =
    sc_capability_intent_profile_wire_decode_v2;

int main(void) {
    return capability_intent_new_v2 == 0 || capability_intent_free_v2 == 0
        || capability_intent_apply_v2 == 0 || capability_intent_snapshot_v2 == 0
        || capability_intent_wire_encode_v2 == 0 || capability_intent_wire_decode_v2 == 0
        || capability_intent_profile_wire_encode_v2 == 0
        || capability_intent_profile_wire_decode_v2 == 0;
}
