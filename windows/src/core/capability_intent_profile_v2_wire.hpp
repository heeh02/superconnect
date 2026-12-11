#pragma once

#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>

namespace superconnect::capability_intent_profile_v2_wire {

inline constexpr std::size_t kCapabilityIntentProfileV2WireMaxBytes = 768;

enum class CapabilityIntentProfileV2Role : std::uint8_t {
    source = 1,
    sink = 2,
    relay = 3,
};

struct CapabilityIntentProfileV2Axes {
    std::uint64_t local_role_bits = 0;
    std::uint64_t source_topology_bits = 0;
    std::uint64_t sink_presentation_bits = 0;
    std::uint64_t input_policy_bits = 0;
    std::uint64_t transport_preference_bits = 0;
    std::uint64_t topology_bits = 0;

    [[nodiscard]] constexpr std::uint64_t capability_bits() const noexcept {
        return local_role_bits | source_topology_bits | sink_presentation_bits
            | input_policy_bits | transport_preference_bits | topology_bits;
    }

    bool operator==(const CapabilityIntentProfileV2Axes&) const = default;
};

/** Local product-composition fact. Only this profile type is accepted by the encoder. */
class ProductCapabilityProfileV2 {
public:
    [[nodiscard]] static std::optional<ProductCapabilityProfileV2> from_axes(
        CapabilityIntentProfileV2Axes axes
    ) noexcept;

    [[nodiscard]] const CapabilityIntentProfileV2Axes& axes() const noexcept { return axes_; }

private:
    explicit ProductCapabilityProfileV2(CapabilityIntentProfileV2Axes axes) : axes_(axes) {}
    CapabilityIntentProfileV2Axes axes_;
};

/** Remote profile fact. This type has no path into the product advertisement encoder. */
class PeerCapabilityProfileV2 {
public:
    [[nodiscard]] static std::optional<PeerCapabilityProfileV2> project_from_wire(
        CapabilityIntentProfileV2Axes axes
    ) noexcept;

    [[nodiscard]] const CapabilityIntentProfileV2Axes& axes() const noexcept { return axes_; }
    [[nodiscard]] std::uint64_t capability_bits() const noexcept {
        return axes_.capability_bits();
    }

private:
    explicit PeerCapabilityProfileV2(CapabilityIntentProfileV2Axes axes) : axes_(axes) {}
    CapabilityIntentProfileV2Axes axes_;
};

struct CapabilityIntentProfileV2ProductAdvertisement {
    std::uint64_t generation;
    std::uint16_t schema_version;
    CapabilityIntentProfileV2Role sender_role;
    ProductCapabilityProfileV2 product_profile;
};

struct CapabilityIntentProfileV2PeerAdvertisement {
    std::uint64_t generation;
    std::uint16_t schema_version;
    CapabilityIntentProfileV2Role sender_role;
    PeerCapabilityProfileV2 peer_profile;
};

enum class WireError : std::uint8_t {
    none = 0,
    rejected,
};

struct CapabilityIntentProfileV2DecodeResult {
    std::optional<CapabilityIntentProfileV2PeerAdvertisement> value;
    WireError error = WireError::none;

    [[nodiscard]] bool ok() const noexcept {
        return error == WireError::none && value.has_value();
    }
};

struct CapabilityIntentProfileV2EncodeResult {
    std::string json;
    WireError error = WireError::none;

    [[nodiscard]] bool ok() const noexcept {
        return error == WireError::none;
    }
};

[[nodiscard]] CapabilityIntentProfileV2DecodeResult decode_capability_intent_profile_v2(
    std::string_view input
) noexcept;
[[nodiscard]] CapabilityIntentProfileV2EncodeResult encode_capability_intent_profile_v2(
    const CapabilityIntentProfileV2ProductAdvertisement& value
) noexcept;

}  // namespace superconnect::capability_intent_profile_v2_wire
