#include "product/windows_product_composition.hpp"

#include "superconnect_capability.h"
#include "superconnect_collaboration_intent.h"

namespace {

constexpr superconnect::WindowsProductComposition kComposition{
    .apiVersion = 1,
    .edition = superconnect::WindowsProductEdition::standard,
    .authorizedCapabilities = SC_CAPABILITY_BIT_MEDIA_RECEIVER
        | SC_CAPABILITY_BIT_PROJECTION_EXTEND
        | SC_CAPABILITY_BIT_PROJECTION_MIRROR
        | SC_CAPABILITY_BIT_PROJECTION_PRIMARY
        | SC_CAPABILITY_BIT_TRANSPORT_TCP,
    .capabilityIntentProductProfile = {
        .local_role_bits = SC_COLLABORATION_INTENT_BIT_ROLE_SINK,
        .source_topology_bits = SC_COLLABORATION_INTENT_BIT_SOURCE_EXTEND
            | SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR
            | SC_COLLABORATION_INTENT_BIT_SOURCE_PRIMARY,
        .sink_presentation_bits = SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED,
        .input_policy_bits = SC_COLLABORATION_INTENT_BIT_INPUT_REMOTE_CONTROL
            | SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY,
        .transport_preference_bits = SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE,
        .topology_bits = SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT,
    },
    .supportsInputReturn = true,
    .internalTest = true,
    .productName = L"Superconnect G1 Mac Peer Internal",
    .windowClassName = L"SuperconnectG1MacPeerInternalWindow",
    .originalFilename = L"superconnect-g1-mac-peer-internal.exe",
};

constexpr superconnect::WindowsProductRuntimeComposition kRuntimeComposition{
    .apiVersion = 1,
    .authorization = superconnect::WindowsProductAuthorization::g1MacPeerInternal,
    .peerSettingsRegistryPath = L"Software\\Superconnect\\Internal\\G1MacPeer",
    .peerSettingsValueName = L"PeerId",
    .peerCredentialDirectory = L"Superconnect\\Internal\\G1MacPeer\\Peers",
    .receiverPort = 8888,
    .receiverLoopbackOnly = false,
    .singleInstanceMutexName = L"Local\\Superconnect.Standard.SingleInstance.v1",
};

}  // namespace

const superconnect::WindowsProductComposition&
superconnect::windows_product_composition() noexcept {
    return kComposition;
}

const superconnect::WindowsProductRuntimeComposition&
superconnect::windows_product_runtime_composition() noexcept {
    return kRuntimeComposition;
}

extern "C" SC_WINDOWS_PRODUCT_EXPORT std::uint32_t
sc_windows_product_composition_api_v1() noexcept {
    return kComposition.apiVersion;
}

extern "C" SC_WINDOWS_PRODUCT_EXPORT std::uint32_t
sc_windows_g1_mac_peer_internal_composition_v1() noexcept {
    return kComposition.apiVersion;
}
