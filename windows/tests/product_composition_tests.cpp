#include "product/windows_product_composition.hpp"

#include "superconnect_capability.h"
#include "superconnect_collaboration_intent.h"

#include <cstdint>
#include <iostream>
#include <string_view>

namespace {

bool require(bool condition, std::string_view message) {
    if (!condition) {
        std::cerr << "product_composition_tests: " << message << '\n';
        return false;
    }
    return true;
}

void write_bits(std::uint64_t value) {
    // Decimal strings preserve the exact UInt64 contract for JSON consumers.
    std::cout << '"' << value << '"';
}

void write_axes(
    const superconnect::capability_intent_profile_v2_wire::CapabilityIntentProfileV2Axes& axes
) {
    std::cout << "{\"localRoleBits\":";
    write_bits(axes.local_role_bits);
    std::cout << ",\"sourceTopologyBits\":";
    write_bits(axes.source_topology_bits);
    std::cout << ",\"sinkPresentationBits\":";
    write_bits(axes.sink_presentation_bits);
    std::cout << ",\"inputPolicyBits\":";
    write_bits(axes.input_policy_bits);
    std::cout << ",\"transportPreferenceBits\":";
    write_bits(axes.transport_preference_bits);
    std::cout << ",\"topologyBits\":";
    write_bits(axes.topology_bits);
    std::cout << '}';
}

void write_profile_json(
    const superconnect::WindowsProductComposition& receiver,
    const superconnect::WindowsSourceProductComposition& source
) {
    std::cout << "{\"schemaVersion\":1,\"platform\":\"windows\","
                 "\"product\":\"standard\",\"profiles\":[{\"role\":\"receiver\","
                 "\"producer\":\"windows_product_composition\",\"compositionApiVersion\":"
              << receiver.apiVersion << ",\"authorizedCapabilities\":";
    write_bits(receiver.authorizedCapabilities);
    std::cout << ",\"supportsInputReturn\":"
              << (receiver.supportsInputReturn ? "true" : "false")
              << ",\"capabilityIntentProfileV2\":";
    write_axes(receiver.capabilityIntentProductProfile);
    std::cout << "},{\"role\":\"source\","
                 "\"producer\":\"windows_source_product_composition\","
                 "\"compositionApiVersion\":"
              << source.apiVersion << ",\"authorizedCapabilities\":";
    write_bits(source.authorizedCapabilities);
    std::cout << ",\"capabilityIntentProfileV2\":";
    write_axes(source.capabilityIntentProductProfile);
    std::cout << "}]}\n";
}

}  // namespace

int main(int argc, char** argv) {
    const bool printProfileJson = argc == 2
        && std::string_view(argv[1]) == "--print-profile-json";
    if (argc != 1 && !printProfileJson) {
        std::cerr << "usage: superconnect_windows_standard_composition_tests "
                     "[--print-profile-json]\n";
        return 2;
    }

    const auto& composition = superconnect::windows_product_composition();
    bool valid = true;
    valid &= require(composition.apiVersion == 1, "unexpected composition API version");
    valid &= require(composition.productName != nullptr, "missing product name");
    valid &= require(composition.windowClassName != nullptr, "missing window class");
    valid &= require(composition.originalFilename != nullptr, "missing executable identity");
    valid &= require(composition.supportsInputReturn, "input return must remain baseline");
    valid &= require(!composition.internalTest, "Standard cannot carry internal-test identity");
    valid &= require(
        (composition.authorizedCapabilities & SC_CAPABILITY_BIT_MEDIA_RECEIVER) != 0,
        "receiver capability missing"
    );
    valid &= require(
        (composition.authorizedCapabilities & SC_CAPABILITY_BIT_MEDIA_HOST) == 0,
        "Receiver composition must not claim the Source role"
    );
    valid &= require(
        (composition.authorizedCapabilities & SC_CAPABILITY_BIT_TRANSPORT_TCP) != 0,
        "TCP capability missing"
    );
    const auto& intent = composition.capabilityIntentProductProfile;
    valid &= require(
        intent.local_role_bits == SC_COLLABORATION_INTENT_BIT_ROLE_SINK,
        "v2 Receiver profile must remain a sink"
    );
    valid &= require(
        intent.sink_presentation_bits == SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED
            && intent.input_policy_bits
                == (SC_COLLABORATION_INTENT_BIT_INPUT_REMOTE_CONTROL
                    | SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY)
            && intent.transport_preference_bits
                == SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE
            && intent.topology_bits == SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT,
        "v2 product profile claims unsupported non-projection axes"
    );

    constexpr std::uint64_t expected = SC_CAPABILITY_BIT_MEDIA_RECEIVER
        | SC_CAPABILITY_BIT_PROJECTION_EXTEND
        | SC_CAPABILITY_BIT_PROJECTION_MIRROR
        | SC_CAPABILITY_BIT_PROJECTION_PRIMARY
        | SC_CAPABILITY_BIT_TRANSPORT_TCP;
    valid &= require(
        composition.edition == superconnect::WindowsProductEdition::standard,
        "Standard edition identity mismatch"
    );
    valid &= require(composition.authorizedCapabilities == expected, "Standard profile mismatch");
    valid &= require(
        intent.source_topology_bits
            == (SC_COLLABORATION_INTENT_BIT_SOURCE_EXTEND
                | SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR
                | SC_COLLABORATION_INTENT_BIT_SOURCE_PRIMARY),
        "Standard v2 projection profile mismatch"
    );
    valid &= require(
        std::wstring_view(composition.productName) == L"Superconnect",
        "Standard product name mismatch"
    );
    valid &= require(
        std::wstring_view(composition.originalFilename) == L"superconnect.exe",
        "Standard executable name mismatch"
    );
    valid &= require(
        sc_windows_standard_composition_v1() == 1,
        "Standard physical marker mismatch"
    );
    const auto& runtime = superconnect::windows_product_runtime_composition();
    valid &= require(
        runtime.apiVersion == 1
            && runtime.authorization
                == superconnect::WindowsProductAuthorization::commercial,
        "Standard must retain commercial authorization"
    );
    valid &= require(
        std::wstring_view(runtime.peerSettingsRegistryPath) == L"Software\\Superconnect"
            && std::wstring_view(runtime.peerSettingsValueName) == L"PeerId"
            && std::wstring_view(runtime.peerCredentialDirectory) == L"Superconnect\\Peers",
        "Standard peer identity or credential namespace changed"
    );

    const auto& source = superconnect::windows_source_product_composition();
    const auto& sourceIntent = source.capabilityIntentProductProfile;
    constexpr std::uint64_t expectedSource = SC_CAPABILITY_BIT_MEDIA_HOST
        | SC_CAPABILITY_BIT_PROJECTION_MIRROR
        | SC_CAPABILITY_BIT_TRANSPORT_TCP;
    valid &= require(source.apiVersion == 1, "unexpected Source composition API version");
    valid &= require(
        source.authorizedCapabilities == expectedSource,
        "Standard Source profile must be Mirror-only"
    );
    valid &= require(
        sourceIntent.local_role_bits == SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE
            && sourceIntent.source_topology_bits
                == SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR
            && sourceIntent.sink_presentation_bits
                == SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED
            && sourceIntent.input_policy_bits
                == SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY
            && sourceIntent.transport_preference_bits
                == SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE
            && sourceIntent.topology_bits == SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT,
        "Standard Source v2 role profile mismatch"
    );

    if (!valid) return 1;
    if (printProfileJson) write_profile_json(composition, source);
    return 0;
}
