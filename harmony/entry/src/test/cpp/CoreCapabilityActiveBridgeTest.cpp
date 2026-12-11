#include "CoreCapabilityActiveBridge.h"

#include <array>
#include <cstdint>
#include <cstdio>

namespace {

constexpr std::uint64_t kGeneration = 42;
constexpr std::uint64_t kReceiverExtendTcp =
    SC_CAPABILITY_BIT_MEDIA_RECEIVER |
    SC_CAPABILITY_BIT_PROJECTION_EXTEND |
    SC_CAPABILITY_BIT_TRANSPORT_TCP;
constexpr std::uint64_t kReceiverAllProjectionTcp =
    kReceiverExtendTcp |
    SC_CAPABILITY_BIT_PROJECTION_MIRROR |
    SC_CAPABILITY_BIT_PROJECTION_PRIMARY;
int failures = 0;

void Check(bool condition, const char* name) {
    if (!condition) {
        std::fprintf(stderr, "FAIL: %s\n", name);
        ++failures;
    }
}

ScCapabilityConfigV1 Config(std::uint8_t projection,
                            std::uint64_t authorized = kReceiverAllProjectionTcp) {
    ScCapabilityConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.generation = kGeneration;
    config.authorized_capabilities = authorized;
    config.side = SC_CAPABILITY_SIDE_SELECTOR;
    config.local_role = SC_CAPABILITY_ROLE_RECEIVER;
    config.desired_peer_role = SC_CAPABILITY_ROLE_HOST;
    config.projection = projection;
    config.transport = SC_CAPABILITY_TRANSPORT_TCP;
    return config;
}

ScCapabilityEventV1 Event(std::uint8_t type) {
    ScCapabilityEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.generation = kGeneration;
    event.event_type = type;
    return event;
}

ScCapabilityEventV1 PeerHello(bool supports_v1) {
    auto event = Event(SC_CAPABILITY_EVENT_PEER_HELLO);
    if (supports_v1) {
        event.has_negotiation_version = 1;
        event.negotiation_version = 1;
    }
    return event;
}

ScCapabilityEventV1 Message(std::uint8_t type, std::uint8_t projection,
                            std::uint64_t capabilities) {
    auto event = Event(type);
    event.has_negotiation_version = 1;
    event.negotiation_version = 1;
    event.capabilities = capabilities;
    event.offerer_role = SC_CAPABILITY_ROLE_HOST;
    event.selector_role = SC_CAPABILITY_ROLE_RECEIVER;
    event.projection = projection;
    event.transport = SC_CAPABILITY_TRANSPORT_TCP;
    return event;
}

struct Batch {
    std::array<ScCapabilityEffectV1, SC_CAPABILITY_MAX_EFFECTS_V1> values{};
    std::size_t count = 0;
};

Batch Apply(superconnect::capability::CapabilityOwner& owner,
            const ScCapabilityEventV1& event) {
    Batch batch;
    Check(owner.Apply(event, batch.values.data(), batch.values.size(), &batch.count) == SC_OK,
          "capability apply status");
    return batch;
}

void TestNegotiatedSelector() {
    superconnect::capability::CapabilityOwner owner(
        Config(SC_CAPABILITY_PROJECTION_MIRROR));
    Check(owner.IsOpen(), "selector opened");
    Check(Apply(owner, PeerHello(true)).count == 0, "selector waits for offer");

    const auto offer = Message(SC_CAPABILITY_EVENT_OFFER,
                               SC_CAPABILITY_PROJECTION_MIRROR,
                               SC_CAPABILITY_BIT_MEDIA_HOST |
                                   SC_CAPABILITY_BIT_PROJECTION_MIRROR |
                                   SC_CAPABILITY_BIT_TRANSPORT_TCP);
    const Batch selection = Apply(owner, offer);
    Check(selection.count == 1 &&
              selection.values[0].effect_type == SC_CAPABILITY_EFFECT_SEND_SELECTION,
          "offer emits selection");
    Check(selection.values[0].capabilities == 0, "selection capabilities are zero");
    Check(Apply(owner, offer).count == 0, "duplicate offer is idempotent");

    const auto commit = Message(SC_CAPABILITY_EVENT_COMMIT,
                                SC_CAPABILITY_PROJECTION_MIRROR, 0);
    const Batch connected = Apply(owner, commit);
    Check(connected.count == 2, "commit emits two terminal projections");
    Check(connected.values[0].effect_type == SC_CAPABILITY_EFFECT_COMMITTED &&
              connected.values[1].effect_type == SC_CAPABILITY_EFFECT_CONNECTED,
          "commit order preserved");
    Check(connected.values[1].local_role == SC_CAPABILITY_ROLE_RECEIVER &&
              connected.values[1].peer_role == SC_CAPABILITY_ROLE_HOST &&
              connected.values[1].projection == SC_CAPABILITY_PROJECTION_MIRROR &&
              connected.values[1].negotiated == 1,
          "negotiated binding preserved");
    Check(Apply(owner, commit).count == 0, "duplicate commit is idempotent");

    auto stale = offer;
    stale.generation += 1;
    const Batch rejected = Apply(owner, stale);
    Check(rejected.count == 1 &&
              rejected.values[0].effect_type == SC_CAPABILITY_EFFECT_REJECTED &&
              rejected.values[0].reason == SC_CAPABILITY_REASON_STALE_GENERATION,
          "stale generation rejected");
}

void TestLegacyAndNoProjectionDowngrade() {
    superconnect::capability::CapabilityOwner legacy(
        Config(SC_CAPABILITY_PROJECTION_EXTEND, kReceiverExtendTcp));
    const Batch connected = Apply(legacy, PeerHello(false));
    Check(connected.count == 2 &&
              connected.values[1].effect_type == SC_CAPABILITY_EFFECT_CONNECTED &&
              connected.values[1].projection == SC_CAPABILITY_PROJECTION_EXTEND &&
              connected.values[1].negotiated == 0,
          "legacy binding remains receiver extend tcp");

    superconnect::capability::CapabilityOwner unauthorized(
        Config(SC_CAPABILITY_PROJECTION_MIRROR, kReceiverExtendTcp));
    Check(!unauthorized.IsOpen(), "unauthorized mirror fails closed at creation");

    superconnect::capability::CapabilityOwner mirrorLegacy(
        Config(SC_CAPABILITY_PROJECTION_MIRROR));
    const Batch frozen = Apply(mirrorLegacy, PeerHello(false));
    Check(frozen.count == 2 &&
              frozen.values[1].projection == SC_CAPABILITY_PROJECTION_EXTEND,
          "legacy mirror request is not rewritten as negotiated mirror");
}

} // namespace

int main() {
    Check(sc_harmony_capability_active_marker_v1() == SC_API_VERSION_V1,
          "active capability ABI marker");
    TestNegotiatedSelector();
    TestLegacyAndNoProjectionDowngrade();
    if (failures == 0) std::puts("PASS: Harmony active Rust capability bridge");
    return failures == 0 ? 0 : 1;
}
