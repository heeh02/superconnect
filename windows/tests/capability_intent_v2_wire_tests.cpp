#include "core/capability_intent_v2_wire.hpp"

#include "superconnect_capability_intent_v2.h"

#include <charconv>
#include <cstdint>
#include <cstdlib>
#include <iostream>
#include <string>
#include <string_view>

namespace {

using namespace superconnect::capability_intent_v2_wire;

static_assert(noexcept(decode_capability_intent_v2_wire(std::string_view{})));
static_assert(noexcept(encode_capability_intent_v2_wire(CapabilityIntentV2WireMessage{})));
static_assert(static_cast<std::uint8_t>(CapabilityIntentV2Role::source)
    == SC_COLLABORATION_INTENT_ROLE_SOURCE);
static_assert(static_cast<std::uint8_t>(CapabilityIntentV2SourceTopology::application)
    == SC_COLLABORATION_INTENT_SOURCE_APPLICATION);
static_assert(static_cast<std::uint8_t>(CapabilityIntentV2SinkPresentation::picture_in_picture)
    == SC_COLLABORATION_INTENT_SINK_PICTURE_IN_PICTURE);
static_assert(static_cast<std::uint8_t>(CapabilityIntentV2InputPolicy::request_control)
    == SC_COLLABORATION_INTENT_INPUT_REQUEST_CONTROL);
static_assert(static_cast<std::uint8_t>(CapabilityIntentV2TransportPreference::automatic)
    == SC_COLLABORATION_INTENT_TRANSPORT_AUTOMATIC);
static_assert(static_cast<std::uint8_t>(CapabilityIntentV2Topology::relayed)
    == SC_COLLABORATION_INTENT_TOPOLOGY_RELAYED);

[[noreturn]] void fail(std::string_view vector, std::string_view message) {
    std::cerr << "FAIL[" << vector << "]: " << message << '\n';
    std::exit(1);
}

void require(bool condition, std::string_view vector, std::string_view message) {
    if (!condition) fail(vector, message);
}

std::uint64_t number(std::string_view input, std::string_view vector) {
    std::uint64_t value = 0;
    const auto result = std::from_chars(input.data(), input.data() + input.size(), value);
    require(result.ec == std::errc{} && result.ptr == input.data() + input.size(),
            vector, "fixture contains a non-canonical number");
    return value;
}

std::uint8_t byte(std::string_view input, std::string_view vector) {
    const auto value = number(input, vector);
    require(value <= UINT8_MAX, vector, "fixture byte is out of range");
    return static_cast<std::uint8_t>(value);
}

void valid_vector(int argc, char** argv) {
    require(argc == 14, "fixture", "valid vector argument count");
    const std::string_view name = argv[2];
    const std::string_view canonical = argv[3];
    const auto decoded = decode_capability_intent_v2_wire(canonical);
    require(decoded.ok(), name, "canonical JSON decodes");
    const auto& value = decoded.value;
    require(static_cast<std::uint8_t>(value.kind) == byte(argv[4], name), name, "kind");
    require(value.generation == number(argv[5], name), name, "generation");
    require(static_cast<std::uint8_t>(value.offerer_role) == byte(argv[6], name),
            name, "offerer role");
    require(static_cast<std::uint8_t>(value.selector_role) == byte(argv[7], name),
            name, "selector role");
    require(static_cast<std::uint8_t>(value.local_role) == byte(argv[8], name),
            name, "phase-local role");
    require(static_cast<std::uint8_t>(value.source_topology) == byte(argv[9], name),
            name, "source topology");
    require(static_cast<std::uint8_t>(value.sink_presentation) == byte(argv[10], name),
            name, "sink presentation");
    require(static_cast<std::uint8_t>(value.input_policy) == byte(argv[11], name),
            name, "input policy");
    require(static_cast<std::uint8_t>(value.transport_preference) == byte(argv[12], name),
            name, "transport preference");
    require(static_cast<std::uint8_t>(value.topology) == byte(argv[13], name),
            name, "topology");
    require(value.negotiation_version == 2, name, "negotiation version");
    require(value.projection == value.source_topology, name, "projection redundancy");
    require(value.transport == value.transport_preference, name, "transport redundancy");
    const auto encoded = encode_capability_intent_v2_wire(value);
    require(encoded.ok() && encoded.json == canonical, name, "canonical round trip");
}

void invalid_vector(int argc, char** argv) {
    require(argc == 4, "fixture", "invalid vector argument count");
    require(!decode_capability_intent_v2_wire(argv[3]).ok(), argv[2],
            "invalid JSON was accepted");
}

}  // namespace

int main(int argc, char** argv) {
    require(!decode_capability_intent_v2_wire(
                std::string(kCapabilityIntentV2WireMaxBytes + 1, 'x')).ok(),
            "adapter-contract", "oversized input accepted");
    if (argc >= 2 && std::string_view(argv[1]) == "valid") {
        valid_vector(argc, argv);
        return 0;
    }
    if (argc >= 2 && std::string_view(argv[1]) == "invalid") {
        invalid_vector(argc, argv);
        return 0;
    }
    fail("fixture", "usage: valid <name> <json> <expected...> | invalid <name> <json>");
}
