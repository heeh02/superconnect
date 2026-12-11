#include "CoreCapabilityIntentV2ActiveBridge.h"
#include <cstdio>
int main() {
    int failures = 0;
    const auto check = [&failures](bool condition, const char* name) {
        if (!condition) { std::fprintf(stderr, "FAIL: %s\n", name); ++failures; }
    };
    check(sc_harmony_capability_intent_v2_active_marker_v2() ==
              SC_CAPABILITY_INTENT_API_VERSION_V2, "active ABI marker");
    constexpr std::uint64_t common = SC_COLLABORATION_INTENT_BIT_SOURCE_APPLICATION |
        SC_COLLABORATION_INTENT_BIT_SINK_FULLSCREEN |
        SC_COLLABORATION_INTENT_BIT_INPUT_REQUEST_CONTROL |
        SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE |
        SC_COLLABORATION_INTENT_BIT_TRANSPORT_LOWEST_LATENCY |
        SC_COLLABORATION_INTENT_BIT_TRANSPORT_AUTOMATIC |
        SC_COLLABORATION_INTENT_BIT_TOPOLOGY_LOCAL_MULTI_PEER;
    ScCapabilityIntentConfigV2 config{};
    config.struct_size = sizeof(config); config.api_version = SC_CAPABILITY_INTENT_API_VERSION_V2;
    config.generation = 91; config.side = SC_CAPABILITY_INTENT_SIDE_OFFERER;
    config.product_capabilities = SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE | common;
    config.peer_capabilities = SC_COLLABORATION_INTENT_BIT_ROLE_SINK | common;
    config.desired_peer_role = SC_COLLABORATION_INTENT_ROLE_SINK;
    config.local_role = SC_COLLABORATION_INTENT_ROLE_SOURCE;
    config.source_topology = SC_COLLABORATION_INTENT_SOURCE_APPLICATION;
    config.sink_presentation = SC_COLLABORATION_INTENT_SINK_FULLSCREEN;
    config.input_policy = SC_COLLABORATION_INTENT_INPUT_REQUEST_CONTROL;
    config.transport_preference = SC_COLLABORATION_INTENT_TRANSPORT_AUTOMATIC;
    config.topology = SC_COLLABORATION_INTENT_TOPOLOGY_LOCAL_MULTI_PEER;
    superconnect::capability_intent_v2::ActiveOwner owner(config);
    check(owner.IsOpen(), "valid config opens");
    ScCapabilityIntentEventV2 hello{};
    hello.struct_size = sizeof(hello); hello.api_version = SC_CAPABILITY_INTENT_API_VERSION_V2;
    hello.generation = 91; hello.event_type = SC_CAPABILITY_INTENT_EVENT_PEER_HELLO;
    hello.negotiation_version = SC_CAPABILITY_INTENT_API_VERSION_V2; hello.has_negotiation_version = 1;
    ScCapabilityIntentEffectV2 effects[SC_CAPABILITY_INTENT_MAX_EFFECTS_V2]{}; std::size_t count = 0;
    check(owner.Apply(hello, effects, SC_CAPABILITY_INTENT_MAX_EFFECTS_V2, &count) == SC_OK &&
              count == 1 && effects[0].effect_type == SC_CAPABILITY_INTENT_EFFECT_SEND_OFFER &&
              effects[0].resolved_transport_preference ==
                  SC_COLLABORATION_INTENT_TRANSPORT_LOWEST_LATENCY,
          "PeerHello emits lowest-latency offer");
    const ScCapabilityIntentSnapshotV2 snapshot = owner.Snapshot();
    check(snapshot.struct_size == sizeof(snapshot) && snapshot.api_version ==
              SC_CAPABILITY_INTENT_API_VERSION_V2 && snapshot.generation == 91, "snapshot header");
    check(owner.Close() == SC_OK && owner.Close() == SC_OK, "close is idempotent");
    auto invalid = config; invalid.product_capabilities &= ~SC_COLLABORATION_INTENT_BIT_SOURCE_APPLICATION;
    check(!superconnect::capability_intent_v2::ActiveOwner(invalid).IsOpen(), "invalid profile rejected");
    if (failures == 0) std::puts("PASS: Harmony capability intent v2 active bridge");
    return failures == 0 ? 0 : 1;
}
