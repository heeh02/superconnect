#include "AndroidCapabilityIntentV2Bridge.h"

#include <array>
#include <cassert>

namespace intent = superconnect::android_capability_intent_v2;

namespace {

constexpr std::uint64_t kSessionAxes =
    SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR |
    SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED |
    SC_COLLABORATION_INTENT_BIT_INPUT_REMOTE_CONTROL |
    SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE |
    SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT;

constexpr std::uint64_t kKatAxes =
    SC_COLLABORATION_INTENT_BIT_SOURCE_APPLICATION |
    SC_COLLABORATION_INTENT_BIT_SINK_FULLSCREEN |
    SC_COLLABORATION_INTENT_BIT_INPUT_REQUEST_CONTROL |
    SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE |
    SC_COLLABORATION_INTENT_BIT_TRANSPORT_LOWEST_LATENCY |
    SC_COLLABORATION_INTENT_BIT_TRANSPORT_AUTOMATIC |
    SC_COLLABORATION_INTENT_BIT_TOPOLOGY_LOCAL_MULTI_PEER;

intent::Config KatConfig(std::uint8_t side, std::uint8_t local_role,
                         std::uint8_t peer_role) {
    intent::Config value{};
    value.generation = 91;
    value.product_capabilities =
        (local_role == SC_COLLABORATION_INTENT_ROLE_SOURCE
             ? SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE
             : SC_COLLABORATION_INTENT_BIT_ROLE_SINK) |
        kKatAxes;
    value.peer_capabilities =
        (peer_role == SC_COLLABORATION_INTENT_ROLE_SOURCE
             ? SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE
             : SC_COLLABORATION_INTENT_BIT_ROLE_SINK) |
        kKatAxes;
    value.side = side;
    value.desired_peer_role = peer_role;
    value.local_role = local_role;
    value.source_topology = SC_COLLABORATION_INTENT_SOURCE_APPLICATION;
    value.sink_presentation = SC_COLLABORATION_INTENT_SINK_FULLSCREEN;
    value.input_policy = SC_COLLABORATION_INTENT_INPUT_REQUEST_CONTROL;
    value.transport_preference = SC_COLLABORATION_INTENT_TRANSPORT_AUTOMATIC;
    value.topology = SC_COLLABORATION_INTENT_TOPOLOGY_LOCAL_MULTI_PEER;
    return value;
}

intent::Config SelectorConfig() {
    intent::Config value{};
    value.generation = 91;
    value.product_capabilities = SC_COLLABORATION_INTENT_BIT_ROLE_SINK | kSessionAxes;
    value.peer_capabilities = SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE | kSessionAxes;
    value.side = SC_CAPABILITY_INTENT_SIDE_SELECTOR;
    value.desired_peer_role = SC_COLLABORATION_INTENT_ROLE_SOURCE;
    value.local_role = SC_COLLABORATION_INTENT_ROLE_SINK;
    value.source_topology = SC_COLLABORATION_INTENT_SOURCE_MIRROR;
    value.sink_presentation = SC_COLLABORATION_INTENT_SINK_WINDOWED;
    value.input_policy = SC_COLLABORATION_INTENT_INPUT_REMOTE_CONTROL;
    value.transport_preference = SC_COLLABORATION_INTENT_TRANSPORT_RELIABLE;
    value.topology = SC_COLLABORATION_INTENT_TOPOLOGY_DIRECT;
    return value;
}

intent::Event Hello() {
    intent::Event value{};
    value.type = SC_CAPABILITY_INTENT_EVENT_PEER_HELLO;
    value.generation = 91;
    value.version = SC_CAPABILITY_INTENT_API_VERSION_V2;
    value.has_version = true;
    return value;
}

intent::Event Message(std::uint8_t type, std::uint8_t local_role) {
    intent::Event value{};
    value.type = type;
    value.generation = 91;
    value.version = SC_CAPABILITY_INTENT_API_VERSION_V2;
    value.has_version = true;
    value.offerer_role = SC_COLLABORATION_INTENT_ROLE_SOURCE;
    value.selector_role = SC_COLLABORATION_INTENT_ROLE_SINK;
    value.projection = SC_COLLABORATION_INTENT_SOURCE_MIRROR;
    value.transport = SC_COLLABORATION_INTENT_TRANSPORT_RELIABLE;
    value.local_role = local_role;
    value.source_topology = SC_COLLABORATION_INTENT_SOURCE_MIRROR;
    value.sink_presentation = SC_COLLABORATION_INTENT_SINK_WINDOWED;
    value.input_policy = SC_COLLABORATION_INTENT_INPUT_REMOTE_CONTROL;
    value.transport_preference = SC_COLLABORATION_INTENT_TRANSPORT_RELIABLE;
    value.topology = SC_COLLABORATION_INTENT_TOPOLOGY_DIRECT;
    return value;
}

intent::Event EventFromEffect(const ScCapabilityIntentEffectV2& effect,
                              std::uint8_t type) {
    intent::Event value{};
    value.type = type;
    value.generation = effect.generation;
    value.version = effect.negotiation_version;
    value.has_version = true;
    value.offerer_role = effect.offerer_role;
    value.selector_role = effect.selector_role;
    value.projection = effect.projection;
    value.transport = effect.transport;
    value.local_role = effect.resolved_local_role;
    value.source_topology = effect.resolved_source_topology;
    value.sink_presentation = effect.resolved_sink_presentation;
    value.input_policy = effect.resolved_input_policy;
    value.transport_preference = effect.resolved_transport_preference;
    value.topology = effect.resolved_topology;
    return value;
}

}  // namespace

int main() {
    intent::Handle* offerer = nullptr;
    intent::Handle* selector = nullptr;
    assert(intent::New(KatConfig(SC_CAPABILITY_INTENT_SIDE_OFFERER,
                                 SC_COLLABORATION_INTENT_ROLE_SOURCE,
                                 SC_COLLABORATION_INTENT_ROLE_SINK),
                       &offerer) == SC_OK);
    assert(intent::New(KatConfig(SC_CAPABILITY_INTENT_SIDE_SELECTOR,
                                 SC_COLLABORATION_INTENT_ROLE_SINK,
                                 SC_COLLABORATION_INTENT_ROLE_SOURCE),
                       &selector) == SC_OK);
    intent::Effects effects{};
    std::array<std::uint8_t, 7> sequence{};
    std::size_t sequence_size = 0;
    const auto remember = [&](const intent::Effects& output) {
        for (std::size_t index = 0; index < output.written; ++index) {
            assert(sequence_size < sequence.size());
            sequence[sequence_size++] = output.values[index].effect_type;
        }
    };
    assert(intent::Apply(offerer, Hello(), &effects) == SC_OK);
    remember(effects);
    assert(effects.values[0].resolved_source_topology ==
           SC_COLLABORATION_INTENT_SOURCE_APPLICATION);
    assert(effects.values[0].resolved_sink_presentation ==
           SC_COLLABORATION_INTENT_SINK_FULLSCREEN);
    assert(effects.values[0].resolved_input_policy ==
           SC_COLLABORATION_INTENT_INPUT_REQUEST_CONTROL);
    assert(effects.values[0].resolved_transport_preference ==
           SC_COLLABORATION_INTENT_TRANSPORT_LOWEST_LATENCY);
    assert(effects.values[0].resolved_topology ==
           SC_COLLABORATION_INTENT_TOPOLOGY_LOCAL_MULTI_PEER);
    const auto kat_offer = EventFromEffect(
        effects.values[0], SC_CAPABILITY_INTENT_EVENT_OFFER);
    assert(intent::Apply(selector, Hello(), &effects) == SC_OK);
    assert(effects.written == 0);
    assert(intent::Apply(selector, kat_offer, &effects) == SC_OK);
    remember(effects);
    const auto kat_selection = EventFromEffect(
        effects.values[0], SC_CAPABILITY_INTENT_EVENT_SELECTION);
    assert(intent::Apply(offerer, kat_selection, &effects) == SC_OK);
    remember(effects);
    const auto kat_commit = EventFromEffect(
        effects.values[0], SC_CAPABILITY_INTENT_EVENT_COMMIT);
    assert(intent::Apply(selector, kat_commit, &effects) == SC_OK);
    remember(effects);
    assert(sequence_size == sequence.size());
    assert((sequence == std::array<std::uint8_t, 7>{1, 2, 3, 4, 5, 4, 5}));
    ScCapabilityIntentSnapshotV2 kat_snapshot{};
    assert(intent::Snapshot(selector, &kat_snapshot) == SC_OK);
    assert(kat_snapshot.binding_source_topology ==
           SC_COLLABORATION_INTENT_SOURCE_APPLICATION);
    assert(kat_snapshot.binding_sink_presentation ==
           SC_COLLABORATION_INTENT_SINK_FULLSCREEN);
    assert(kat_snapshot.binding_input_policy ==
           SC_COLLABORATION_INTENT_INPUT_REQUEST_CONTROL);
    assert(kat_snapshot.binding_transport_preference ==
           SC_COLLABORATION_INTENT_TRANSPORT_LOWEST_LATENCY);
    assert(kat_snapshot.binding_topology ==
           SC_COLLABORATION_INTENT_TOPOLOGY_LOCAL_MULTI_PEER);
    assert(intent::Free(offerer) == SC_OK);
    assert(intent::Free(selector) == SC_OK);

    intent::Handle* handle = nullptr;
    assert(intent::New(SelectorConfig(), &handle) == SC_OK);
    assert(handle != nullptr);

    assert(intent::Apply(handle, Hello(), &effects) == SC_OK);
    assert(effects.written == 0);

    const auto offer = Message(SC_CAPABILITY_INTENT_EVENT_OFFER,
                               SC_COLLABORATION_INTENT_ROLE_SOURCE);
    assert(intent::Apply(handle, offer, &effects) == SC_OK);
    assert(effects.written == 1);
    assert(effects.values[0].effect_type == SC_CAPABILITY_INTENT_EFFECT_SEND_SELECTION);
    assert(effects.values[0].resolved_local_role == SC_COLLABORATION_INTENT_ROLE_SINK);
    assert(effects.values[0].resolved_source_topology ==
           SC_COLLABORATION_INTENT_SOURCE_MIRROR);
    assert(effects.values[0].resolved_input_policy ==
           SC_COLLABORATION_INTENT_INPUT_REMOTE_CONTROL);

    const auto commit = Message(SC_CAPABILITY_INTENT_EVENT_COMMIT,
                                SC_COLLABORATION_INTENT_ROLE_SINK);
    assert(intent::Apply(handle, commit, &effects) == SC_OK);
    assert(effects.written == 2);
    assert(effects.values[0].effect_type == SC_CAPABILITY_INTENT_EFFECT_COMMITTED);
    assert(effects.values[1].effect_type == SC_CAPABILITY_INTENT_EFFECT_CONNECTED);

    ScCapabilityIntentSnapshotV2 snapshot{};
    assert(intent::Snapshot(handle, &snapshot) == SC_OK);
    assert(snapshot.generation == 91);
    assert(snapshot.has_binding == 1);
    assert(snapshot.binding_negotiated == 1);
    assert(snapshot.binding_local_role == SC_COLLABORATION_INTENT_ROLE_SINK);
    assert(snapshot.binding_peer_role == SC_COLLABORATION_INTENT_ROLE_SOURCE);
    assert(snapshot.binding_source_topology == SC_COLLABORATION_INTENT_SOURCE_MIRROR);

    assert(intent::Free(handle) == SC_OK);
    assert(intent::New(SelectorConfig(), nullptr) == SC_INVALID_ARGUMENT);
    return 0;
}
