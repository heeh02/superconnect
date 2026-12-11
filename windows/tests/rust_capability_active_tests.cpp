#include "core/rust_capability.hpp"
#include "product/windows_product_composition.hpp"

#include "superconnect_capability_intent_v2.h"
#include "superconnect_collaboration_intent.h"

#include <array>
#include <cstdlib>
#include <cstddef>
#include <cstdint>
#include <iostream>
#include <string>
#include <string_view>

namespace {

using superconnect::RustCapabilityEffectBatch;
using superconnect::RustCapabilityEvent;
using superconnect::RustCapabilityNegotiation;

constexpr std::uint64_t kGeneration = 41;
constexpr std::uint64_t kMirrorAuthorization =
    SC_CAPABILITY_BIT_MEDIA_RECEIVER
    | SC_CAPABILITY_BIT_PROJECTION_MIRROR
    | SC_CAPABILITY_BIT_TRANSPORT_TCP;

void require(bool condition, std::string_view message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        std::exit(1);
    }
}

RustCapabilityEffectBatch apply(
    RustCapabilityNegotiation& runtime,
    const RustCapabilityEvent& event
) {
    RustCapabilityEffectBatch effects;
    require(runtime.apply(event, effects) == SC_OK, "capability event applies");
    return effects;
}

RustCapabilityNegotiation mirror_selector() {
    return RustCapabilityNegotiation(
        kGeneration,
        kMirrorAuthorization,
        SC_CAPABILITY_SIDE_SELECTOR,
        SC_CAPABILITY_ROLE_RECEIVER,
        SC_CAPABILITY_ROLE_HOST,
        SC_CAPABILITY_PROJECTION_MIRROR
    );
}

void typed_selector_is_rust_authoritative() {
    auto runtime = mirror_selector();
    require(runtime.available(), "valid receiver capability runtime is available");
    auto effects = apply(runtime, {
        .type = SC_CAPABILITY_EVENT_PEER_HELLO,
        .generation = kGeneration,
        .negotiationVersion = 1,
        .hasNegotiationVersion = true,
    });
    require(effects.count == 0, "selector waits for a typed offer");

    const RustCapabilityEvent offer{
        .type = SC_CAPABILITY_EVENT_OFFER,
        .generation = kGeneration,
        .capabilities = SC_CAPABILITY_BIT_MEDIA_HOST
            | SC_CAPABILITY_BIT_PROJECTION_MIRROR
            | SC_CAPABILITY_BIT_TRANSPORT_TCP,
        .negotiationVersion = 1,
        .hasNegotiationVersion = true,
        .offererRole = SC_CAPABILITY_ROLE_HOST,
        .selectorRole = SC_CAPABILITY_ROLE_RECEIVER,
        .projection = SC_CAPABILITY_PROJECTION_MIRROR,
        .transport = SC_CAPABILITY_TRANSPORT_TCP,
    };
    effects = apply(runtime, offer);
    require(effects.count == 1
                && effects.values[0].effect_type == SC_CAPABILITY_EFFECT_SEND_SELECTION
                && effects.values[0].projection == SC_CAPABILITY_PROJECTION_MIRROR,
            "Rust selects the exact authorized mirror offer");
    require(apply(runtime, offer).count == 0, "duplicate offer is idempotent");

    RustCapabilityEvent staleCommit{
        .type = SC_CAPABILITY_EVENT_COMMIT,
        .generation = kGeneration - 1,
        .negotiationVersion = 1,
        .hasNegotiationVersion = true,
        .offererRole = SC_CAPABILITY_ROLE_HOST,
        .selectorRole = SC_CAPABILITY_ROLE_RECEIVER,
        .projection = SC_CAPABILITY_PROJECTION_MIRROR,
        .transport = SC_CAPABILITY_TRANSPORT_TCP,
    };
    effects = apply(runtime, staleCommit);
    require(effects.count == 1
                && effects.values[0].effect_type == SC_CAPABILITY_EFFECT_REJECTED
                && effects.values[0].reason == SC_CAPABILITY_REASON_STALE_GENERATION,
            "stale generation is rejected without advancing");

    staleCommit.generation = kGeneration;
    effects = apply(runtime, staleCommit);
    require(effects.count == 2
                && effects.values[0].effect_type == SC_CAPABILITY_EFFECT_COMMITTED
                && effects.values[1].effect_type == SC_CAPABILITY_EFFECT_CONNECTED
                && effects.values[1].local_role == SC_CAPABILITY_ROLE_RECEIVER
                && effects.values[1].peer_role == SC_CAPABILITY_ROLE_HOST
                && effects.values[1].projection == SC_CAPABILITY_PROJECTION_MIRROR
                && effects.values[1].negotiated == 1,
            "commit yields the typed receiver binding once");
    require(apply(runtime, staleCommit).count == 0, "duplicate commit is idempotent");
}

void legacy_and_invalid_inputs_fail_closed() {
    const auto legacyAuthorization = kMirrorAuthorization
        | SC_CAPABILITY_BIT_PROJECTION_EXTEND;
    RustCapabilityNegotiation legacy(
        kGeneration,
        legacyAuthorization,
        SC_CAPABILITY_SIDE_SELECTOR,
        SC_CAPABILITY_ROLE_RECEIVER,
        SC_CAPABILITY_ROLE_HOST,
        SC_CAPABILITY_PROJECTION_MIRROR
    );
    auto effects = apply(legacy, {
        .type = SC_CAPABILITY_EVENT_PEER_HELLO,
        .generation = kGeneration,
    });
    require(effects.count == 2
                && effects.values[1].effect_type == SC_CAPABILITY_EFFECT_CONNECTED
                && effects.values[1].projection == SC_CAPABILITY_PROJECTION_EXTEND
                && effects.values[1].negotiated == 0,
            "legacy binding remains fixed receiver/host/extend/TCP");

    RustCapabilityNegotiation invalid(
        kGeneration,
        kMirrorAuthorization | (UINT64_C(1) << 63),
        SC_CAPABILITY_SIDE_SELECTOR,
        SC_CAPABILITY_ROLE_RECEIVER,
        SC_CAPABILITY_ROLE_HOST,
        SC_CAPABILITY_PROJECTION_MIRROR
    );
    require(!invalid.available(), "unknown edition capability bits fail closed");
}

class IntentHandle final {
public:
    explicit IntentHandle(ScCapabilityIntentNegotiationV2* handle) : handle_(handle) {}
    ~IntentHandle() {
        if (handle_ != nullptr && sc_capability_intent_negotiation_free_v2(handle_) != SC_OK) {
            std::abort();
        }
    }

    IntentHandle(const IntentHandle&) = delete;
    IntentHandle& operator=(const IntentHandle&) = delete;

    [[nodiscard]] ScCapabilityIntentNegotiationV2* get() const noexcept { return handle_; }

private:
    ScCapabilityIntentNegotiationV2* handle_;
};

struct IntentEffects final {
    std::array<ScCapabilityIntentEffectV2, SC_CAPABILITY_INTENT_MAX_EFFECTS_V2> values{};
    std::size_t count = 0;
};

ScCapabilityIntentConfigV2 intent_config(
    std::uint64_t generation,
    std::uint64_t productCapabilities,
    std::uint64_t peerCapabilities,
    std::uint8_t side,
    std::uint8_t desiredPeerRole,
    std::uint8_t localRole,
    std::uint8_t inputPolicy
) {
    ScCapabilityIntentConfigV2 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_CAPABILITY_INTENT_API_VERSION_V2;
    config.generation = generation;
    config.product_capabilities = productCapabilities;
    config.peer_capabilities = peerCapabilities;
    config.side = side;
    config.desired_peer_role = desiredPeerRole;
    config.local_role = localRole;
    config.source_topology = SC_COLLABORATION_INTENT_SOURCE_MIRROR;
    config.sink_presentation = SC_COLLABORATION_INTENT_SINK_WINDOWED;
    config.input_policy = inputPolicy;
    config.transport_preference = SC_COLLABORATION_INTENT_TRANSPORT_RELIABLE;
    config.topology = SC_COLLABORATION_INTENT_TOPOLOGY_DIRECT;
    return config;
}

IntentHandle new_intent(
    const ScCapabilityIntentConfigV2& config, std::string_view path
) {
    ScCapabilityIntentNegotiationV2* handle = nullptr;
    require(
        sc_capability_intent_negotiation_new_v2(&config, &handle) == SC_OK && handle != nullptr,
        path
    );
    return IntentHandle(handle);
}

ScCapabilityIntentEventV2 peer_hello(std::uint64_t generation) {
    ScCapabilityIntentEventV2 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_CAPABILITY_INTENT_API_VERSION_V2;
    event.generation = generation;
    event.negotiation_version = SC_CAPABILITY_INTENT_API_VERSION_V2;
    event.event_type = SC_CAPABILITY_INTENT_EVENT_PEER_HELLO;
    event.has_negotiation_version = 1;
    return event;
}

ScCapabilityIntentEventV2 event_from_effect(
    const ScCapabilityIntentEffectV2& effect, std::uint8_t eventType
) {
    ScCapabilityIntentEventV2 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_CAPABILITY_INTENT_API_VERSION_V2;
    event.generation = effect.generation;
    event.negotiation_version = effect.negotiation_version;
    event.event_type = eventType;
    event.has_negotiation_version = 1;
    event.offerer_role = effect.offerer_role;
    event.selector_role = effect.selector_role;
    event.projection = effect.projection;
    event.transport = effect.transport;
    event.local_role = effect.resolved_local_role;
    event.source_topology = effect.resolved_source_topology;
    event.sink_presentation = effect.resolved_sink_presentation;
    event.input_policy = effect.resolved_input_policy;
    event.transport_preference = effect.resolved_transport_preference;
    event.topology = effect.resolved_topology;
    return event;
}

IntentEffects apply_intent(
    IntentHandle& handle, const ScCapabilityIntentEventV2& event, std::string_view path
) {
    IntentEffects effects;
    require(
        sc_capability_intent_negotiation_apply_v2(
            handle.get(), &event, effects.values.data(), effects.values.size(), &effects.count
        ) == SC_OK
            && effects.count <= effects.values.size(),
        path
    );
    return effects;
}

std::uint64_t source_profile_bits(std::uint64_t inputBit) {
    return SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE
        | SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR
        | SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED
        | inputBit
        | SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE
        | SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT;
}

void canonical_intent_v2_path(
    std::string_view name, std::uint8_t inputPolicy, std::uint64_t inputBit
) {
    constexpr std::uint64_t generation = 1001;
    const auto& composition = superconnect::windows_product_composition();
    const auto receiverProfileBits = composition.capabilityIntentProductProfile.capability_bits();
    const auto sourceProfileBits = source_profile_bits(inputBit);
    const std::string receiverPath = std::string(name)
        + " receiver canonical Rust intent-v2 config";
    const std::string sourcePath = std::string(name) + " source canonical Rust intent-v2 config";

    auto receiver = new_intent(
        intent_config(
            generation, receiverProfileBits, sourceProfileBits,
            SC_CAPABILITY_INTENT_SIDE_SELECTOR,
            SC_COLLABORATION_INTENT_ROLE_SOURCE,
            SC_COLLABORATION_INTENT_ROLE_SINK,
            inputPolicy
        ),
        receiverPath
    );
    auto source = new_intent(
        intent_config(
            generation, sourceProfileBits, receiverProfileBits,
            SC_CAPABILITY_INTENT_SIDE_OFFERER,
            SC_COLLABORATION_INTENT_ROLE_SINK,
            SC_COLLABORATION_INTENT_ROLE_SOURCE,
            inputPolicy
        ),
        sourcePath
    );

    const auto sourceHello = apply_intent(
        source, peer_hello(generation), "source v2 peer hello"
    );
    require(
        sourceHello.count == 1
            && sourceHello.values[0].effect_type == SC_CAPABILITY_INTENT_EFFECT_SEND_OFFER,
        "source emits the canonical v2 offer"
    );
    const auto receiverHello = apply_intent(
        receiver, peer_hello(generation), "receiver v2 peer hello"
    );
    require(receiverHello.count == 0, "receiver waits for the canonical v2 offer");

    const auto selected = apply_intent(
        receiver,
        event_from_effect(sourceHello.values[0], SC_CAPABILITY_INTENT_EVENT_OFFER),
        "receiver selects the canonical v2 offer"
    );
    require(
        selected.count == 1
            && selected.values[0].effect_type == SC_CAPABILITY_INTENT_EFFECT_SEND_SELECTION,
        "receiver emits the canonical v2 selection"
    );

    const auto sourceTerminal = apply_intent(
        source,
        event_from_effect(selected.values[0], SC_CAPABILITY_INTENT_EVENT_SELECTION),
        "source commits the canonical v2 selection"
    );
    require(
        sourceTerminal.count == 3
            && sourceTerminal.values[0].effect_type == SC_CAPABILITY_INTENT_EFFECT_SEND_COMMIT
            && sourceTerminal.values[1].effect_type == SC_CAPABILITY_INTENT_EFFECT_COMMITTED
            && sourceTerminal.values[2].effect_type == SC_CAPABILITY_INTENT_EFFECT_CONNECTED,
        "source reaches the canonical v2 committed/connected path"
    );

    const auto receiverTerminal = apply_intent(
        receiver,
        event_from_effect(sourceTerminal.values[0], SC_CAPABILITY_INTENT_EVENT_COMMIT),
        "receiver applies the canonical v2 commit"
    );
    require(
        receiverTerminal.count == 2
            && receiverTerminal.values[0].effect_type == SC_CAPABILITY_INTENT_EFFECT_COMMITTED
            && receiverTerminal.values[1].effect_type == SC_CAPABILITY_INTENT_EFFECT_CONNECTED,
        "receiver reaches the canonical v2 committed/connected path"
    );
    for (const auto* connected : {&sourceTerminal.values[2], &receiverTerminal.values[1]}) {
        require(
            connected->negotiated == 1
                && connected->projection == SC_COLLABORATION_INTENT_SOURCE_MIRROR
                && connected->transport == SC_COLLABORATION_INTENT_TRANSPORT_RELIABLE
                && connected->resolved_source_topology
                    == SC_COLLABORATION_INTENT_SOURCE_MIRROR
                && connected->resolved_input_policy == inputPolicy
                && connected->resolved_topology == SC_COLLABORATION_INTENT_TOPOLOGY_DIRECT,
            "canonical v2 binding preserves all requested axes"
        );
    }

    ScCapabilityIntentSnapshotV2 snapshot{};
    snapshot.struct_size = sizeof(snapshot);
    snapshot.api_version = SC_CAPABILITY_INTENT_API_VERSION_V2;
    require(
        sc_capability_intent_negotiation_snapshot_v2(receiver.get(), &snapshot) == SC_OK
            && snapshot.has_binding == 1
            && snapshot.binding_negotiated == 1
            && snapshot.binding_local_role == SC_COLLABORATION_INTENT_ROLE_SINK
            && snapshot.binding_peer_role == SC_COLLABORATION_INTENT_ROLE_SOURCE
            && snapshot.binding_source_topology == SC_COLLABORATION_INTENT_SOURCE_MIRROR
            && snapshot.binding_input_policy == inputPolicy
            && snapshot.binding_transport_preference
                == SC_COLLABORATION_INTENT_TRANSPORT_RELIABLE
            && snapshot.binding_topology == SC_COLLABORATION_INTENT_TOPOLOGY_DIRECT,
        "receiver snapshot proves the canonical v2 binding"
    );
}

void capability_intent_v2_product_profile_paths() {
    canonical_intent_v2_path(
        "ViewOnly Mirror Reliable Direct Source",
        SC_COLLABORATION_INTENT_INPUT_VIEW_ONLY,
        SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY
    );
    canonical_intent_v2_path(
        "RemoteControl Mirror Reliable Direct Source",
        SC_COLLABORATION_INTENT_INPUT_REMOTE_CONTROL,
        SC_COLLABORATION_INTENT_BIT_INPUT_REMOTE_CONTROL
    );
}

}  // namespace

int main() {
    require(sc_windows_capability_active_marker_v1() == 1,
            "Windows product links the active Rust capability adapter");
    typed_selector_is_rust_authoritative();
    legacy_and_invalid_inputs_fail_closed();
    capability_intent_v2_product_profile_paths();
    std::cout << "Windows active Rust capability tests passed\n";
    return 0;
}
