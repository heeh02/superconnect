#include "win/windows_product_admission.hpp"

#include "commercial/commercial_grant.hpp"
#include "product/windows_product_composition.hpp"
#include "win/windows_commercial_access.hpp"
#include "win/windows_gui_projection.hpp"

#include "superconnect_capability.h"
#include "superconnect_collaboration_intent.h"

#include <string_view>

namespace superconnect {
namespace {

bool g1_mac_peer_internal_composition_valid() noexcept {
    const auto& product = windows_product_composition();
    const auto& runtime = windows_product_runtime_composition();
    return product.apiVersion == 1
        && product.internalTest
        && runtime.apiVersion == 1
        && runtime.authorization == WindowsProductAuthorization::g1MacPeerInternal
        && runtime.peerSettingsRegistryPath != nullptr
        && !std::wstring_view(runtime.peerSettingsRegistryPath).empty()
        && runtime.peerSettingsValueName != nullptr
        && !std::wstring_view(runtime.peerSettingsValueName).empty()
        && runtime.peerCredentialDirectory != nullptr
        && !std::wstring_view(runtime.peerCredentialDirectory).empty()
        && runtime.receiverPort == 8888
        && !runtime.receiverLoopbackOnly
        && runtime.singleInstanceMutexName != nullptr
        && std::wstring_view(runtime.singleInstanceMutexName)
            == L"Local\\Superconnect.Standard.SingleInstance.v1";
}

bool windows_linux_development_composition_valid() noexcept {
    const auto& product = windows_product_composition();
    const auto& source = windows_source_product_composition();
    const auto& runtime = windows_product_runtime_composition();
    constexpr std::uint64_t receiverCapabilities = SC_CAPABILITY_BIT_MEDIA_RECEIVER
        | SC_CAPABILITY_BIT_PROJECTION_MIRROR
        | SC_CAPABILITY_BIT_TRANSPORT_TCP;
    constexpr std::uint64_t sourceCapabilities = SC_CAPABILITY_BIT_MEDIA_HOST
        | SC_CAPABILITY_BIT_PROJECTION_MIRROR
        | SC_CAPABILITY_BIT_TRANSPORT_TCP;
    const auto& receiverIntent = product.capabilityIntentProductProfile;
    const auto& sourceIntent = source.capabilityIntentProductProfile;
    return product.apiVersion == 1
        && product.edition == WindowsProductEdition::windowsLinuxDevelopmentInternal
        && product.internalTest
        && product.authorizedCapabilities == receiverCapabilities
        && !product.supportsInputReturn
        && receiverIntent.local_role_bits == SC_COLLABORATION_INTENT_BIT_ROLE_SINK
        && receiverIntent.source_topology_bits == SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR
        && receiverIntent.sink_presentation_bits == SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED
        && receiverIntent.input_policy_bits == SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY
        && receiverIntent.transport_preference_bits
            == SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE
        && receiverIntent.topology_bits == SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT
        && source.apiVersion == 1
        && source.authorizedCapabilities == sourceCapabilities
        && sourceIntent.local_role_bits == SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE
        && sourceIntent.source_topology_bits == SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR
        && sourceIntent.sink_presentation_bits == SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED
        && sourceIntent.input_policy_bits == SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY
        && sourceIntent.transport_preference_bits
            == SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE
        && sourceIntent.topology_bits == SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT
        && runtime.apiVersion == 1
        && runtime.authorization
            == WindowsProductAuthorization::windowsLinuxDevelopmentInternal
        && runtime.peerSettingsRegistryPath != nullptr
        && std::wstring_view(runtime.peerSettingsRegistryPath)
            == L"Software\\Superconnect\\Internal\\WindowsLinuxDevelopment"
        && runtime.peerSettingsValueName != nullptr
        && std::wstring_view(runtime.peerSettingsValueName) == L"PeerId"
        && runtime.peerCredentialDirectory != nullptr
        && std::wstring_view(runtime.peerCredentialDirectory)
            == L"Superconnect\\Internal\\WindowsLinuxDevelopment\\Peers"
        && runtime.receiverPort == 8890
        && runtime.receiverLoopbackOnly
        && runtime.singleInstanceMutexName != nullptr
        && std::wstring_view(runtime.singleInstanceMutexName)
            == L"Local\\Superconnect.Internal.WindowsLinuxDevelopment.SingleInstance.v1"
        && product.productName != nullptr
        && std::wstring_view(product.productName)
            == L"Superconnect Windows-Linux Development (Internal)"
        && product.windowClassName != nullptr
        && std::wstring_view(product.windowClassName)
            == L"SuperconnectWindowsLinuxDevelopmentInternalWindow"
        && product.originalFilename != nullptr
        && std::wstring_view(product.originalFilename)
            == L"superconnect-windows-linux-development-internal.exe";
}

bool internal_composition_valid() noexcept {
    return g1_mac_peer_internal_composition_valid()
        || windows_linux_development_composition_valid();
}

bool standard_composition_valid() noexcept {
    const auto& product = windows_product_composition();
    const auto& runtime = windows_product_runtime_composition();
    return product.apiVersion == 1
        && !product.internalTest
        && runtime.apiVersion == 1
        && runtime.authorization == WindowsProductAuthorization::commercial
        && runtime.receiverPort == 8888
        && !runtime.receiverLoopbackOnly
        && runtime.singleInstanceMutexName != nullptr
        && std::wstring_view(runtime.singleInstanceMutexName)
            == L"Local\\Superconnect.Standard.SingleInstance.v1";
}

}  // namespace

bool windows_product_internal_test() noexcept {
    return internal_composition_valid();
}

bool windows_product_uses_commercial_authorization() noexcept {
    return standard_composition_valid();
}

bool windows_receiver_product_authorized() noexcept {
    if (internal_composition_valid()) return true;
    return standard_composition_valid()
        && windows_gui_receiver_access_allowed(windows_commercial_access().snapshot());
}

bool windows_source_product_authorized() noexcept {
    if (internal_composition_valid()) return true;
    if (!standard_composition_valid()) return false;
    auto& access = windows_commercial_access();
    const auto snapshot = access.snapshot();
    if (!snapshot.authorized || !snapshot.fenceBound || !snapshot.listenerFence.valid()) {
        return false;
    }
    const auto authorization = access.authorization();
    return authorization
        && authorization->verified().grant == CommercialRuntimeGrant::allDevice
        && windows_commercial_access_listener_allowed(snapshot.listenerFence);
}

}  // namespace superconnect
