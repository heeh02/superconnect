#include "core/capability_intent_profile_v2_wire.hpp"
#include "core/capability_intent_v2_wire.hpp"
#include "superconnect_capability_intent_v2.h"

#include <optional>
#include <utility>

namespace {

constexpr std::uint64_t kRoleMask = SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE
    | SC_COLLABORATION_INTENT_BIT_ROLE_SINK | SC_COLLABORATION_INTENT_BIT_ROLE_RELAY;
constexpr std::uint64_t kSourceMask = SC_COLLABORATION_INTENT_BIT_SOURCE_EXTEND | SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR | SC_COLLABORATION_INTENT_BIT_SOURCE_PRIMARY | SC_COLLABORATION_INTENT_BIT_SOURCE_APPLICATION;
constexpr std::uint64_t kSinkMask = SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED | SC_COLLABORATION_INTENT_BIT_SINK_FULLSCREEN | SC_COLLABORATION_INTENT_BIT_SINK_PICTURE_IN_PICTURE;
constexpr std::uint64_t kInputMask = SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY | SC_COLLABORATION_INTENT_BIT_INPUT_REMOTE_CONTROL | SC_COLLABORATION_INTENT_BIT_INPUT_REQUEST_CONTROL;
constexpr std::uint64_t kTransportMask = SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE | SC_COLLABORATION_INTENT_BIT_TRANSPORT_LOWEST_LATENCY | SC_COLLABORATION_INTENT_BIT_TRANSPORT_AUTOMATIC;
constexpr std::uint64_t kTopologyMask = SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT | SC_COLLABORATION_INTENT_BIT_TOPOLOGY_LOCAL_MULTI_PEER | SC_COLLABORATION_INTENT_BIT_TOPOLOGY_RELAYED;

bool valid_axis(std::uint64_t value, std::uint64_t mask) noexcept {
    return value != 0 && (value & ~mask) == 0;
}

bool valid_axes(
    const superconnect::capability_intent_profile_v2_wire::CapabilityIntentProfileV2Axes& axes
) noexcept {
    return valid_axis(axes.local_role_bits, kRoleMask)
        && valid_axis(axes.source_topology_bits, kSourceMask)
        && valid_axis(axes.sink_presentation_bits, kSinkMask)
        && valid_axis(axes.input_policy_bits, kInputMask)
        && valid_axis(axes.transport_preference_bits, kTransportMask)
        && valid_axis(axes.topology_bits, kTopologyMask);
}

template <typename Value>
using Encoder = ScStatus (*)(const Value*, std::uint8_t*, std::size_t, std::size_t*);

template <typename Value>
std::optional<std::string> encode_with_core(
    const Value& value, Encoder<Value> encode, std::size_t max_bytes) noexcept {
    try {
        std::size_t needed = 0;
        if (encode(&value, nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL
            || needed == 0 || needed > max_bytes) {
            return std::nullopt;
        }
        std::string output(needed, '\0');
        std::size_t written = needed;
        if (encode(&value, reinterpret_cast<std::uint8_t*>(output.data()), output.size(),
                   &written) != SC_OK || written != needed) {
            return std::nullopt;
        }
        return output;
    } catch (...) {
        return std::nullopt;
    }
}

std::uint8_t event_type(
    superconnect::capability_intent_v2_wire::CapabilityIntentV2WireKind kind) noexcept {
    using enum superconnect::capability_intent_v2_wire::CapabilityIntentV2WireKind;
    switch (kind) {
    case offer: return SC_CAPABILITY_INTENT_EVENT_OFFER;
    case selection: return SC_CAPABILITY_INTENT_EVENT_SELECTION;
    case commit: return SC_CAPABILITY_INTENT_EVENT_COMMIT;
    }
    return 0;
}

std::optional<superconnect::capability_intent_v2_wire::CapabilityIntentV2WireKind>
wire_kind(std::uint8_t type) noexcept {
    using superconnect::capability_intent_v2_wire::CapabilityIntentV2WireKind;
    switch (type) {
    case SC_CAPABILITY_INTENT_EVENT_OFFER: return CapabilityIntentV2WireKind::offer;
    case SC_CAPABILITY_INTENT_EVENT_SELECTION: return CapabilityIntentV2WireKind::selection;
    case SC_CAPABILITY_INTENT_EVENT_COMMIT: return CapabilityIntentV2WireKind::commit;
    default: return std::nullopt;
    }
}

}  // namespace

namespace superconnect::capability_intent_v2_wire {

CapabilityIntentV2WireDecodeResult decode_capability_intent_v2_wire(
    std::string_view input) noexcept {
    if (input.size() > kCapabilityIntentV2WireMaxBytes) return {.error = WireError::rejected};
    ScCapabilityIntentEventV2 output{};
    output.struct_size = sizeof(output);
    output.api_version = SC_CAPABILITY_INTENT_API_VERSION_V2;
    if (sc_capability_intent_wire_decode_v2(
            reinterpret_cast<const std::uint8_t*>(input.data()), input.size(), &output) != SC_OK) {
        return {.error = WireError::rejected};
    }
    const auto kind = wire_kind(output.event_type);
    if (!kind) return {.error = WireError::rejected};
    return {.value = {
        .kind = *kind,
        .generation = output.generation,
        .negotiation_version = output.negotiation_version,
        .offerer_role = static_cast<CapabilityIntentV2Role>(output.offerer_role),
        .selector_role = static_cast<CapabilityIntentV2Role>(output.selector_role),
        .projection = static_cast<CapabilityIntentV2SourceTopology>(output.projection),
        .transport = static_cast<CapabilityIntentV2TransportPreference>(output.transport),
        .local_role = static_cast<CapabilityIntentV2Role>(output.local_role),
        .source_topology = static_cast<CapabilityIntentV2SourceTopology>(output.source_topology),
        .sink_presentation = static_cast<CapabilityIntentV2SinkPresentation>(output.sink_presentation),
        .input_policy = static_cast<CapabilityIntentV2InputPolicy>(output.input_policy),
        .transport_preference = static_cast<CapabilityIntentV2TransportPreference>(output.transport_preference),
        .topology = static_cast<CapabilityIntentV2Topology>(output.topology),
    }};
}

CapabilityIntentV2WireEncodeResult encode_capability_intent_v2_wire(
    const CapabilityIntentV2WireMessage& value) noexcept {
    ScCapabilityIntentEventV2 input{};
    input.struct_size = sizeof(input);
    input.api_version = SC_CAPABILITY_INTENT_API_VERSION_V2;
    input.generation = value.generation;
    input.negotiation_version = value.negotiation_version;
    input.event_type = event_type(value.kind);
    input.has_negotiation_version = 1;
    input.offerer_role = static_cast<std::uint8_t>(value.offerer_role);
    input.selector_role = static_cast<std::uint8_t>(value.selector_role);
    input.projection = static_cast<std::uint8_t>(value.projection);
    input.transport = static_cast<std::uint8_t>(value.transport);
    input.local_role = static_cast<std::uint8_t>(value.local_role);
    input.source_topology = static_cast<std::uint8_t>(value.source_topology);
    input.sink_presentation = static_cast<std::uint8_t>(value.sink_presentation);
    input.input_policy = static_cast<std::uint8_t>(value.input_policy);
    input.transport_preference = static_cast<std::uint8_t>(value.transport_preference);
    input.topology = static_cast<std::uint8_t>(value.topology);
    auto json = encode_with_core(input, sc_capability_intent_wire_encode_v2,
                                 kCapabilityIntentV2WireMaxBytes);
    return json ? CapabilityIntentV2WireEncodeResult{.json = std::move(*json)}
                : CapabilityIntentV2WireEncodeResult{.error = WireError::rejected};
}

}  // namespace superconnect::capability_intent_v2_wire

namespace superconnect::capability_intent_profile_v2_wire {

std::optional<ProductCapabilityProfileV2> ProductCapabilityProfileV2::from_axes(
    CapabilityIntentProfileV2Axes axes) noexcept {
    return valid_axes(axes) ? std::optional<ProductCapabilityProfileV2>{ProductCapabilityProfileV2{axes}}
                            : std::nullopt;
}

std::optional<PeerCapabilityProfileV2> PeerCapabilityProfileV2::project_from_wire(
    CapabilityIntentProfileV2Axes axes) noexcept {
    return valid_axes(axes) ? std::optional<PeerCapabilityProfileV2>{PeerCapabilityProfileV2{axes}}
                            : std::nullopt;
}

CapabilityIntentProfileV2DecodeResult decode_capability_intent_profile_v2(
    std::string_view input) noexcept {
    if (input.size() > kCapabilityIntentProfileV2WireMaxBytes) return {.error = WireError::rejected};
    ScCapabilityIntentProfileV2 output{};
    output.struct_size = sizeof(output);
    output.api_version = SC_CAPABILITY_INTENT_API_VERSION_V2;
    if (sc_capability_intent_profile_wire_decode_v2(
            reinterpret_cast<const std::uint8_t*>(input.data()), input.size(), &output) != SC_OK) {
        return {.error = WireError::rejected};
    }
    const CapabilityIntentProfileV2Axes axes{
        output.capabilities & kRoleMask, output.capabilities & kSourceMask,
        output.capabilities & kSinkMask, output.capabilities & kInputMask,
        output.capabilities & kTransportMask, output.capabilities & kTopologyMask,
    };
    const auto peer = PeerCapabilityProfileV2::project_from_wire(axes);
    if (!peer) return {.error = WireError::rejected};
    return {.value = CapabilityIntentProfileV2PeerAdvertisement{
        output.generation, SC_CAPABILITY_INTENT_API_VERSION_V2,
        static_cast<CapabilityIntentProfileV2Role>(output.sender_role), *peer,
    }};
}

CapabilityIntentProfileV2EncodeResult encode_capability_intent_profile_v2(
    const CapabilityIntentProfileV2ProductAdvertisement& value) noexcept {
    ScCapabilityIntentProfileV2 input{};
    input.struct_size = sizeof(input);
    input.api_version = value.schema_version;
    input.generation = value.generation;
    input.capabilities = value.product_profile.axes().capability_bits();
    input.sender_role = static_cast<std::uint8_t>(value.sender_role);
    auto json = encode_with_core(input, sc_capability_intent_profile_wire_encode_v2,
                                 kCapabilityIntentProfileV2WireMaxBytes);
    return json ? CapabilityIntentProfileV2EncodeResult{.json = std::move(*json)}
                : CapabilityIntentProfileV2EncodeResult{.error = WireError::rejected};
}

}  // namespace superconnect::capability_intent_profile_v2_wire
