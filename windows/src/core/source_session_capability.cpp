#include "core/source_session.hpp"

#include "core/capability_intent_profile_v2_wire.hpp"
#include "core/capability_intent_v2_wire.hpp"

#include <string>

namespace superconnect {
namespace {

using namespace capability_intent_profile_v2_wire;
using namespace capability_intent_v2_wire;

constexpr CapabilityIntentProfileV2Axes source_axes() noexcept {
    return {
        .local_role_bits = SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE,
        .source_topology_bits = SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR,
        .sink_presentation_bits = SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED,
        .input_policy_bits = SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY,
        .transport_preference_bits = SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE,
        .topology_bits = SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT,
    };
}

RustCapabilityIntentEvent peer_hello(std::uint64_t generation) noexcept {
    return {
        .type = SC_CAPABILITY_INTENT_EVENT_PEER_HELLO,
        .generation = generation,
        .negotiationVersion = SC_CAPABILITY_INTENT_API_VERSION_V2,
        .hasNegotiationVersion = true,
    };
}

std::uint8_t event_type(CapabilityIntentV2WireKind kind) noexcept {
    switch (kind) {
    case CapabilityIntentV2WireKind::offer:
        return SC_CAPABILITY_INTENT_EVENT_OFFER;
    case CapabilityIntentV2WireKind::selection:
        return SC_CAPABILITY_INTENT_EVENT_SELECTION;
    case CapabilityIntentV2WireKind::commit:
        return SC_CAPABILITY_INTENT_EVENT_COMMIT;
    }
    return 0;
}

}  // namespace

std::optional<std::string> SourceSession::encode_capability(
    const ScCapabilityIntentEffectV2& effect
) const {
    CapabilityIntentV2WireKind kind{};
    switch (effect.effect_type) {
    case SC_CAPABILITY_INTENT_EFFECT_SEND_OFFER:
        kind = CapabilityIntentV2WireKind::offer;
        break;
    case SC_CAPABILITY_INTENT_EFFECT_SEND_SELECTION:
        kind = CapabilityIntentV2WireKind::selection;
        break;
    case SC_CAPABILITY_INTENT_EFFECT_SEND_COMMIT:
        kind = CapabilityIntentV2WireKind::commit;
        break;
    default:
        return std::nullopt;
    }
    const CapabilityIntentV2WireMessage message{
        .kind = kind,
        .generation = effect.generation,
        .negotiation_version = effect.negotiation_version,
        .offerer_role = static_cast<CapabilityIntentV2Role>(effect.offerer_role),
        .selector_role = static_cast<CapabilityIntentV2Role>(effect.selector_role),
        .projection = static_cast<CapabilityIntentV2SourceTopology>(effect.projection),
        .transport = static_cast<CapabilityIntentV2TransportPreference>(effect.transport),
        .local_role = static_cast<CapabilityIntentV2Role>(effect.resolved_local_role),
        .source_topology = static_cast<CapabilityIntentV2SourceTopology>(
            effect.resolved_source_topology),
        .sink_presentation = static_cast<CapabilityIntentV2SinkPresentation>(
            effect.resolved_sink_presentation),
        .input_policy = static_cast<CapabilityIntentV2InputPolicy>(effect.resolved_input_policy),
        .transport_preference = static_cast<CapabilityIntentV2TransportPreference>(
            effect.resolved_transport_preference),
        .topology = static_cast<CapabilityIntentV2Topology>(effect.resolved_topology),
    };
    const auto encoded = encode_capability_intent_v2_wire(message);
    return encoded.ok() ? std::optional<std::string>{encoded.json} : std::nullopt;
}

void SourceSession::begin_capabilities(std::uint64_t operation) {
    if (operation == 0 || capabilityOperation_ != 0 || capability_) {
        fail("source capability operation is not single-owner");
        return;
    }
    capabilityOperation_ = operation;
    capabilityWrites_ = 0;
    capabilityProfileReceived_ = false;
    capabilityCommitted_ = false;
    capabilityConnected_ = false;
    capabilityBindingApplied_ = false;
    capabilityFailed_ = false;
    const auto product = ProductCapabilityProfileV2::from_axes(source_axes());
    if (!product) {
        fail("source capability product profile is invalid");
        return;
    }
    const auto encoded = encode_capability_intent_profile_v2({
        .generation = generation_,
        .schema_version = SC_CAPABILITY_INTENT_API_VERSION_V2,
        .sender_role = CapabilityIntentProfileV2Role::source,
        .product_profile = *product,
    });
    if (!encoded.ok()) {
        fail("source capability product profile encoding failed");
        return;
    }
    ++capabilityWrites_;
    const bool sent = send_control(
        std::span(reinterpret_cast<const std::uint8_t*>(encoded.json.data()), encoded.json.size()),
        [this](bool success) {
            if (terminal_) return;
            if (!success) {
                finish_capabilities(false);
                return;
            }
            if (capabilityWrites_ > 0) --capabilityWrites_;
            finish_capabilities(true);
        });
    if (!sent && !terminal_) finish_capabilities(false);
    if (!terminal_) transition(SourceSessionState::negotiating);
}

void SourceSession::receive_capability_profile(std::span<const std::uint8_t> payload) {
    if (terminal_ || capabilityOperation_ == 0 || capabilityProfileReceived_) {
        fail("unexpected or duplicate source capability profile");
        return;
    }
    const std::string json(reinterpret_cast<const char*>(payload.data()), payload.size());
    const auto decoded = decode_capability_intent_profile_v2(json);
    if (!decoded.ok() || decoded.value->schema_version != SC_CAPABILITY_INTENT_API_VERSION_V2
        || decoded.value->sender_role != CapabilityIntentProfileV2Role::sink
        || decoded.value->generation != generation_) {
        fail("malformed source peer capability profile");
        return;
    }
    capabilityProfileReceived_ = true;
    const auto axes = decoded.value->peer_profile.axes();
    capability_ = std::make_unique<RustCapabilityIntentNegotiation>(
        generation_, source_axes().capability_bits(), axes.capability_bits(),
        static_cast<std::uint8_t>(SC_CAPABILITY_INTENT_SIDE_OFFERER),
        static_cast<std::uint8_t>(SC_COLLABORATION_INTENT_ROLE_SINK),
        static_cast<std::uint8_t>(SC_COLLABORATION_INTENT_ROLE_SOURCE),
        static_cast<std::uint8_t>(SC_COLLABORATION_INTENT_SOURCE_MIRROR),
        static_cast<std::uint8_t>(SC_COLLABORATION_INTENT_SINK_WINDOWED),
        static_cast<std::uint8_t>(SC_COLLABORATION_INTENT_INPUT_VIEW_ONLY),
        static_cast<std::uint8_t>(SC_COLLABORATION_INTENT_TRANSPORT_RELIABLE),
        static_cast<std::uint8_t>(SC_COLLABORATION_INTENT_TOPOLOGY_DIRECT)
    );
    if (!capability_->available()) {
        fail("source capability intent product is not authorized");
        return;
    }
    apply_capability_event({
        .type = SC_CAPABILITY_INTENT_EVENT_PEER_HELLO,
        .generation = generation_,
        .negotiationVersion = SC_CAPABILITY_INTENT_API_VERSION_V2,
        .hasNegotiationVersion = true,
    });
}

void SourceSession::receive_capability_intent(std::span<const std::uint8_t> payload) {
    if (terminal_ || capabilityOperation_ == 0 || !capability_) {
        fail("source capability intent arrived before profile");
        return;
    }
    const std::string json(reinterpret_cast<const char*>(payload.data()), payload.size());
    const auto decoded = decode_capability_intent_v2_wire(json);
    if (!decoded.ok() || decoded.value.kind != CapabilityIntentV2WireKind::selection
        || decoded.value.generation != generation_
        || decoded.value.offerer_role != CapabilityIntentV2Role::source
        || decoded.value.selector_role != CapabilityIntentV2Role::sink) {
        fail("source capability selection is not canonical");
        return;
    }
    const auto& value = decoded.value;
    apply_capability_event({
        .type = event_type(value.kind),
        .generation = value.generation,
        .negotiationVersion = value.negotiation_version,
        .hasNegotiationVersion = true,
        .offererRole = static_cast<std::uint8_t>(value.offerer_role),
        .selectorRole = static_cast<std::uint8_t>(value.selector_role),
        .projection = static_cast<std::uint8_t>(value.projection),
        .transport = static_cast<std::uint8_t>(value.transport),
        .localRole = static_cast<std::uint8_t>(value.local_role),
        .sourceTopology = static_cast<std::uint8_t>(value.source_topology),
        .sinkPresentation = static_cast<std::uint8_t>(value.sink_presentation),
        .inputPolicy = static_cast<std::uint8_t>(value.input_policy),
        .transportPreference = static_cast<std::uint8_t>(value.transport_preference),
        .topology = static_cast<std::uint8_t>(value.topology),
    });
}

void SourceSession::apply_capability_event(const RustCapabilityIntentEvent& event) {
    if (!capability_ || event.generation != generation_) {
        fail("source capability intent owner is unavailable");
        return;
    }
    RustCapabilityIntentEffectBatch effects;
    if (capability_->apply(event, effects) != SC_OK) {
        finish_capabilities(false);
        return;
    }
    for (std::size_t index = 0; index < effects.count && !terminal_; ++index) {
        const auto& effect = effects.values[index];
        switch (effect.effect_type) {
        case SC_CAPABILITY_INTENT_EFFECT_SEND_OFFER:
        case SC_CAPABILITY_INTENT_EFFECT_SEND_COMMIT: {
            const auto wire = encode_capability(effect);
            if (!wire) {
                finish_capabilities(false);
                return;
            }
            ++capabilityWrites_;
            if (!send_control(
                    std::span(reinterpret_cast<const std::uint8_t*>(wire->data()), wire->size()),
                    [this](bool success) {
                        if (terminal_) return;
                        if (!success) {
                            finish_capabilities(false);
                            return;
                        }
                        if (capabilityWrites_ > 0) --capabilityWrites_;
                        finish_capabilities(true);
                    })) {
                finish_capabilities(false);
                return;
            }
            break;
        }
        case SC_CAPABILITY_INTENT_EFFECT_COMMITTED:
            capabilityCommitted_ = true;
            break;
        case SC_CAPABILITY_INTENT_EFFECT_CONNECTED: {
            const bool valid =
                effect.generation == generation_
                && effect.local_role == SC_COLLABORATION_INTENT_ROLE_SOURCE
                && effect.peer_role == SC_COLLABORATION_INTENT_ROLE_SINK
                && effect.negotiated == 1
                && effect.resolved_local_role == SC_COLLABORATION_INTENT_ROLE_SOURCE
                && effect.resolved_source_topology == SC_COLLABORATION_INTENT_SOURCE_MIRROR
                && effect.resolved_sink_presentation == SC_COLLABORATION_INTENT_SINK_WINDOWED
                && effect.resolved_input_policy == SC_COLLABORATION_INTENT_INPUT_VIEW_ONLY
                && effect.resolved_transport_preference
                    == SC_COLLABORATION_INTENT_TRANSPORT_RELIABLE
                && effect.resolved_topology == SC_COLLABORATION_INTENT_TOPOLOGY_DIRECT
                && effect.projection == SC_COLLABORATION_INTENT_SOURCE_MIRROR
                && effect.transport == SC_COLLABORATION_INTENT_TRANSPORT_RELIABLE;
            if (!valid) {
                finish_capabilities(false);
                return;
            }
            capabilityConnected_ = true;
            if (!capabilityBindingApplied_) {
                capabilityBindingApplied_ = true;
                const SourceCapabilityBinding binding{
                    .localRole = effect.local_role,
                    .peerRole = effect.peer_role,
                    .projection = effect.projection,
                    .sourceTopology = effect.resolved_source_topology,
                    .sinkPresentation = effect.resolved_sink_presentation,
                    .inputPolicy = effect.resolved_input_policy,
                    .transportPreference = effect.resolved_transport_preference,
                    .topology = effect.resolved_topology,
                    .negotiated = true,
                };
                if (callbacks_.onCapabilityBinding
                    && !callbacks_.onCapabilityBinding(binding)) {
                    finish_capabilities(false);
                    return;
                }
            }
            break;
        }
        case SC_CAPABILITY_INTENT_EFFECT_REJECTED:
        case SC_CAPABILITY_INTENT_EFFECT_FATAL:
            finish_capabilities(false);
            return;
        default:
            finish_capabilities(false);
            return;
        }
    }
    finish_capabilities(true);
}

void SourceSession::finish_capabilities(bool success) {
    if (terminal_ || capabilityOperation_ == 0) return;
    if (!success) {
        fail("source capability intent negotiation failed");
        return;
    }
    if (!capabilityCommitted_ || !capabilityConnected_ || capabilityWrites_ != 0) return;
    const auto operation = capabilityOperation_;
    capabilityOperation_ = 0;
    capability_.reset();
    auto event = ScSessionEventV1{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = SC_SESSION_EVENT_CAPABILITIES_COMMITTED;
    event.generation = generation_;
    event.presence = SC_SESSION_FIELD_GENERATION | SC_SESSION_FIELD_OPERATION;
    event.operation = operation;
    event.success = 1;
    apply_event(event);
}

}  // namespace superconnect
