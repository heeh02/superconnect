#include "AndroidCapabilityBridge.h"

#include <cassert>

namespace capability = superconnect::android_capability;

namespace {

constexpr std::uint64_t kReceiver = SC_CAPABILITY_BIT_MEDIA_RECEIVER;
constexpr std::uint64_t kHost = SC_CAPABILITY_BIT_MEDIA_HOST;
constexpr std::uint64_t kTcp = SC_CAPABILITY_BIT_TRANSPORT_TCP;

capability::Event PeerHello(std::uint64_t generation, bool negotiated) {
    capability::Event event{};
    event.type = SC_CAPABILITY_EVENT_PEER_HELLO;
    event.generation = generation;
    event.has_version = negotiated;
    event.version = negotiated ? 1 : 0;
    return event;
}

capability::Event Message(std::uint8_t type, std::uint64_t generation,
                          std::uint8_t projection, std::uint64_t capabilities = 0) {
    capability::Event event{};
    event.type = type;
    event.generation = generation;
    event.capabilities = capabilities;
    event.version = 1;
    event.has_version = true;
    event.offerer_role = SC_CAPABILITY_ROLE_HOST;
    event.selector_role = SC_CAPABILITY_ROLE_RECEIVER;
    event.projection = projection;
    event.transport = SC_CAPABILITY_TRANSPORT_TCP;
    return event;
}

}  // namespace

int main() {
    capability::Handle* negotiated = nullptr;
    const auto mirror_bits = kReceiver | SC_CAPABILITY_BIT_PROJECTION_MIRROR | kTcp;
    assert(capability::New(41, mirror_bits, SC_CAPABILITY_PROJECTION_MIRROR, &negotiated) == SC_OK);
    capability::Effects effects{};
    assert(capability::Apply(negotiated, PeerHello(41, true), &effects) == SC_OK);
    assert(effects.written == 0);
    auto offer = Message(SC_CAPABILITY_EVENT_OFFER, 41, SC_CAPABILITY_PROJECTION_MIRROR,
                         kHost | SC_CAPABILITY_BIT_PROJECTION_MIRROR | kTcp);
    assert(capability::Apply(negotiated, offer, &effects) == SC_OK);
    assert(effects.written == 1);
    assert(effects.values[0].effect_type == SC_CAPABILITY_EFFECT_SEND_SELECTION);
    auto commit = Message(SC_CAPABILITY_EVENT_COMMIT, 41, SC_CAPABILITY_PROJECTION_MIRROR);
    assert(capability::Apply(negotiated, commit, &effects) == SC_OK);
    assert(effects.written == 2);
    assert(effects.values[0].effect_type == SC_CAPABILITY_EFFECT_COMMITTED);
    assert(effects.values[1].effect_type == SC_CAPABILITY_EFFECT_CONNECTED);
    assert(effects.values[1].local_role == SC_CAPABILITY_ROLE_RECEIVER);
    assert(effects.values[1].peer_role == SC_CAPABILITY_ROLE_HOST);
    assert(effects.values[1].projection == SC_CAPABILITY_PROJECTION_MIRROR);
    assert(effects.values[1].negotiated == 1);
    assert(capability::Free(negotiated) == SC_OK);

    capability::Handle* legacy = nullptr;
    const auto free_bits = kReceiver | SC_CAPABILITY_BIT_PROJECTION_EXTEND | kTcp;
    assert(capability::New(42, free_bits, SC_CAPABILITY_PROJECTION_EXTEND, &legacy) == SC_OK);
    assert(capability::Apply(legacy, PeerHello(42, false), &effects) == SC_OK);
    assert(effects.written == 2);
    assert(effects.values[1].effect_type == SC_CAPABILITY_EFFECT_CONNECTED);
    assert(effects.values[1].projection == SC_CAPABILITY_PROJECTION_EXTEND);
    assert(effects.values[1].negotiated == 0);
    assert(capability::Free(legacy) == SC_OK);

    capability::Handle* forbidden = nullptr;
    assert(capability::New(43, free_bits, SC_CAPABILITY_PROJECTION_MIRROR, &forbidden) != SC_OK);
    assert(forbidden == nullptr);
    return 0;
}
