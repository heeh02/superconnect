#include "product/windows_product_composition.hpp"

#include "superconnect_capability.h"
#include "superconnect_collaboration_intent.h"

#include <cstdint>
#include <iostream>
#include <string_view>

namespace {

bool require(bool condition, std::string_view message) {
    if (!condition) std::cerr << "g1_mac_peer_internal_composition_tests: " << message << '\n';
    return condition;
}

void write_bits(std::uint64_t value) {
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
                 "\"product\":\"g1-mac-peer-internal\",\"internalTest\":true,"
                 "\"profiles\":[{\"role\":\"receiver\",\"compositionApiVersion\":"
              << receiver.apiVersion << ",\"authorizedCapabilities\":";
    write_bits(receiver.authorizedCapabilities);
    std::cout << ",\"supportsInputReturn\":"
              << (receiver.supportsInputReturn ? "true" : "false")
              << ",\"capabilityIntentProfileV2\":";
    write_axes(receiver.capabilityIntentProductProfile);
    std::cout << "},{\"role\":\"source\",\"compositionApiVersion\":"
              << source.apiVersion << ",\"authorizedCapabilities\":";
    write_bits(source.authorizedCapabilities);
    std::cout << ",\"capabilityIntentProfileV2\":";
    write_axes(source.capabilityIntentProductProfile);
    std::cout << "}]}\n";
}

}  // namespace

int main(int argc, char** argv) {
    const bool printProfile = argc == 2
        && std::string_view(argv[1]) == "--print-profile-json";
    if (argc != 1 && !printProfile) {
        std::cerr << "usage: superconnect_windows_g1_mac_peer_internal_composition_tests "
                     "[--print-profile-json]\n";
        return 2;
    }

    const auto& receiver = superconnect::windows_product_composition();
    const auto& source = superconnect::windows_source_product_composition();
    const auto& runtime = superconnect::windows_product_runtime_composition();
    bool valid = true;
    constexpr std::uint64_t expectedReceiver = SC_CAPABILITY_BIT_MEDIA_RECEIVER
        | SC_CAPABILITY_BIT_PROJECTION_EXTEND
        | SC_CAPABILITY_BIT_PROJECTION_MIRROR
        | SC_CAPABILITY_BIT_PROJECTION_PRIMARY
        | SC_CAPABILITY_BIT_TRANSPORT_TCP;
    constexpr std::uint64_t expectedSource = SC_CAPABILITY_BIT_MEDIA_HOST
        | SC_CAPABILITY_BIT_PROJECTION_MIRROR
        | SC_CAPABILITY_BIT_TRANSPORT_TCP;
    valid &= require(receiver.apiVersion == 1 && runtime.apiVersion == 1,
                     "composition API version mismatch");
    valid &= require(receiver.edition == superconnect::WindowsProductEdition::standard,
                     "internal execution identity must not create a commercial edition");
    valid &= require(receiver.internalTest, "internal identity marker missing");
    valid &= require(receiver.authorizedCapabilities == expectedReceiver,
                     "receiver profile differs from compiled native effects");
    valid &= require(source.authorizedCapabilities == expectedSource,
                     "source profile differs from compiled native effects");
    valid &= require(receiver.supportsInputReturn,
                     "compiled Windows input effect unexpectedly absent");
    valid &= require(
        runtime.authorization
            == superconnect::WindowsProductAuthorization::g1MacPeerInternal,
        "internal admission kind missing");
    valid &= require(
        std::wstring_view(receiver.productName) == L"Superconnect G1 Mac Peer Internal"
            && std::wstring_view(receiver.originalFilename)
                == L"superconnect-g1-mac-peer-internal.exe"
            && std::wstring_view(receiver.windowClassName)
                == L"SuperconnectG1MacPeerInternalWindow",
        "visible internal executable identity mismatch");
    valid &= require(
        std::wstring_view(runtime.peerSettingsRegistryPath)
            == L"Software\\Superconnect\\Internal\\G1MacPeer"
            && std::wstring_view(runtime.peerSettingsValueName) == L"PeerId"
            && std::wstring_view(runtime.peerCredentialDirectory)
                == L"Superconnect\\Internal\\G1MacPeer\\Peers",
        "internal settings or credential namespace mismatch");
    valid &= require(
        std::wstring_view(runtime.peerSettingsRegistryPath) != L"Software\\Superconnect"
            && std::wstring_view(runtime.peerCredentialDirectory) != L"Superconnect\\Peers",
        "internal target aliases Standard identity or paired data");
    valid &= require(sc_windows_product_composition_api_v1() == 1
                         && sc_windows_g1_mac_peer_internal_composition_v1() == 1,
                     "internal physical markers missing");

    if (!valid) return 1;
    if (printProfile) write_profile_json(receiver, source);
    return 0;
}
