#pragma once

#include <cstddef>
#include <cstdint>
#include <string>
#include <string_view>

namespace superconnect::capability_intent_v2_wire {

inline constexpr std::size_t kCapabilityIntentV2WireMaxBytes = 1024;

enum class CapabilityIntentV2WireKind : std::uint8_t {
    offer = 1,
    selection = 2,
    commit = 3,
};

enum class CapabilityIntentV2Role : std::uint8_t {
    source = 1,
    sink = 2,
    relay = 3,
};

enum class CapabilityIntentV2SourceTopology : std::uint8_t {
    extend = 1,
    mirror = 2,
    primary = 3,
    application = 4,
};

enum class CapabilityIntentV2SinkPresentation : std::uint8_t {
    windowed = 1,
    fullscreen = 2,
    picture_in_picture = 3,
};

enum class CapabilityIntentV2InputPolicy : std::uint8_t {
    view_only = 1,
    remote_control = 2,
    request_control = 3,
};

enum class CapabilityIntentV2TransportPreference : std::uint8_t {
    reliable = 1,
    lowest_latency = 2,
    automatic = 3,
};

enum class CapabilityIntentV2Topology : std::uint8_t {
    direct = 1,
    local_multi_peer = 2,
    relayed = 3,
};

struct CapabilityIntentV2WireMessage {
    CapabilityIntentV2WireKind kind{};
    std::uint64_t generation = 0;
    std::uint16_t negotiation_version = 0;
    CapabilityIntentV2Role offerer_role{};
    CapabilityIntentV2Role selector_role{};
    CapabilityIntentV2SourceTopology projection{};
    CapabilityIntentV2TransportPreference transport{};
    CapabilityIntentV2Role local_role{};
    CapabilityIntentV2SourceTopology source_topology{};
    CapabilityIntentV2SinkPresentation sink_presentation{};
    CapabilityIntentV2InputPolicy input_policy{};
    CapabilityIntentV2TransportPreference transport_preference{};
    CapabilityIntentV2Topology topology{};

    bool operator==(const CapabilityIntentV2WireMessage&) const = default;
};

enum class WireError : std::uint8_t {
    none = 0,
    rejected,
};

struct CapabilityIntentV2WireDecodeResult {
    CapabilityIntentV2WireMessage value{};
    WireError error = WireError::none;

    [[nodiscard]] bool ok() const noexcept {
        return error == WireError::none;
    }
};

struct CapabilityIntentV2WireEncodeResult {
    std::string json;
    WireError error = WireError::none;

    [[nodiscard]] bool ok() const noexcept {
        return error == WireError::none;
    }
};

[[nodiscard]] CapabilityIntentV2WireDecodeResult decode_capability_intent_v2_wire(
    std::string_view input
) noexcept;
[[nodiscard]] CapabilityIntentV2WireEncodeResult encode_capability_intent_v2_wire(
    const CapabilityIntentV2WireMessage& value
) noexcept;

}  // namespace superconnect::capability_intent_v2_wire
