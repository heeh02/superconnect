#include "core/capability_intent_profile_v2_wire.hpp"

#include "superconnect_capability_intent_v2.h"

#include <charconv>
#include <concepts>
#include <cstdlib>
#include <iostream>
#include <string>
#include <string_view>
#include <utility>

using namespace superconnect::capability_intent_profile_v2_wire;

namespace {

[[noreturn]] void fail(std::string_view test, std::string_view message) {
    std::cerr << test << ": " << message << '\n';
    std::exit(1);
}

void require(bool condition, std::string_view test, std::string_view message) {
    if (!condition) fail(test, message);
}

std::uint64_t decimal(std::string_view input, std::string_view test) {
    std::uint64_t value = 0;
    const auto result = std::from_chars(input.data(), input.data() + input.size(), value);
    require(result.ec == std::errc{} && result.ptr == input.data() + input.size(),
            test, "fixture decimal is invalid");
    return value;
}

CapabilityIntentProfileV2Role role(std::string_view input, std::string_view test) {
    const auto raw = decimal(input, test);
    require(raw >= 1 && raw <= 3, test, "fixture role is invalid");
    return static_cast<CapabilityIntentProfileV2Role>(raw);
}

CapabilityIntentProfileV2Axes axes(char** argv, std::string_view test) {
    return {
        .local_role_bits = decimal(argv[6], test),
        .source_topology_bits = decimal(argv[7], test),
        .sink_presentation_bits = decimal(argv[8], test),
        .input_policy_bits = decimal(argv[9], test),
        .transport_preference_bits = decimal(argv[10], test),
        .topology_bits = decimal(argv[11], test),
    };
}

template <typename Profile>
concept DirectlyEncodableProfile = requires(Profile profile) {
    encode_capability_intent_profile_v2({
        .generation = 1,
        .schema_version = 2,
        .sender_role = CapabilityIntentProfileV2Role::source,
        .product_profile = profile,
    });
};

static_assert(DirectlyEncodableProfile<ProductCapabilityProfileV2>);
static_assert(!DirectlyEncodableProfile<PeerCapabilityProfileV2>);
static_assert(noexcept(decode_capability_intent_profile_v2(std::string_view{})));
static_assert(noexcept(encode_capability_intent_profile_v2(
    std::declval<const CapabilityIntentProfileV2ProductAdvertisement&>())));
static_assert(static_cast<std::uint8_t>(CapabilityIntentProfileV2Role::source)
    == SC_COLLABORATION_INTENT_ROLE_SOURCE);
static_assert(static_cast<std::uint8_t>(CapabilityIntentProfileV2Role::relay)
    == SC_COLLABORATION_INTENT_ROLE_RELAY);

void model_contract() {
    constexpr std::string_view test = "profile-model-contract";
    CapabilityIntentProfileV2Axes axes{1, 256, 65'536, 16'777'216,
                                       4'294'967'296, 1'099'511'627'776};
    require(ProductCapabilityProfileV2::from_axes(axes).has_value(),
            test, "valid product axes rejected");
    axes.source_topology_bits |= 1;
    require(!ProductCapabilityProfileV2::from_axes(axes),
            test, "cross-axis product bits accepted");
    axes = {1, 256, 65'536, 16'777'216, 4'294'967'296, 0};
    require(!PeerCapabilityProfileV2::project_from_wire(axes),
            test, "zero peer axis accepted");
}

void valid_vector(int argc, char** argv) {
    require(argc == 13, argv[2], "valid vector argument count");
    const std::string_view test = argv[2];
    const auto expected_axes = axes(argv, test);
    const auto decoded = decode_capability_intent_profile_v2(argv[3]);
    require(decoded.ok(), test, "valid vector rejected");
    require(decoded.value->generation == decimal(argv[4], test), test, "generation mismatch");
    require(decoded.value->sender_role == role(argv[5], test), test, "sender role mismatch");
    require(decoded.value->peer_profile.axes() == expected_axes, test, "peer axes mismatch");
    require(decoded.value->peer_profile.capability_bits() == decimal(argv[12], test),
            test, "peer capability union mismatch");

    const auto product = ProductCapabilityProfileV2::from_axes(expected_axes);
    require(product.has_value(), test, "expected product profile rejected");
    const auto encoded = encode_capability_intent_profile_v2({
        .generation = decimal(argv[4], test),
        .schema_version = 2,
        .sender_role = role(argv[5], test),
        .product_profile = *product,
    });
    require(encoded.ok() && encoded.json == argv[3], test, "canonical encoding mismatch");
}

void invalid_vector(int argc, char** argv) {
    require(argc == 4, argc > 2 ? argv[2] : "invalid", "invalid vector argument count");
    require(!decode_capability_intent_profile_v2(argv[3]).ok(), argv[2],
            "invalid vector accepted");
}

}  // namespace

int main(int argc, char** argv) {
    model_contract();
    require(!decode_capability_intent_profile_v2(
                std::string(kCapabilityIntentProfileV2WireMaxBytes + 1, ' ')).ok(),
            "adapter-contract", "oversized input accepted");
    if (argc > 1 && std::string_view(argv[1]) == "valid") {
        valid_vector(argc, argv);
        return 0;
    }
    if (argc > 1 && std::string_view(argv[1]) == "invalid") {
        invalid_vector(argc, argv);
        return 0;
    }
    fail("profile-v2-cli", "expected valid or invalid mode");
}
