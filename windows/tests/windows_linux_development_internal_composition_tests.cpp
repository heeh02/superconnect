#include "product/windows_product_composition.hpp"

#include "superconnect_capability.h"
#include "superconnect_collaboration_intent.h"

#include <iostream>
#include <string_view>

namespace {

bool require(bool condition, std::string_view message) {
    if (condition) return true;
    std::cerr << "windows_linux_development_internal_composition_tests: "
              << message << '\n';
    return false;
}

}  // namespace

int main() {
    const auto& receiver = superconnect::windows_product_composition();
    const auto& source = superconnect::windows_source_product_composition();
    const auto& runtime = superconnect::windows_product_runtime_composition();
    constexpr std::uint64_t receiverCapabilities = SC_CAPABILITY_BIT_MEDIA_RECEIVER
        | SC_CAPABILITY_BIT_PROJECTION_MIRROR
        | SC_CAPABILITY_BIT_TRANSPORT_TCP;
    constexpr std::uint64_t sourceCapabilities = SC_CAPABILITY_BIT_MEDIA_HOST
        | SC_CAPABILITY_BIT_PROJECTION_MIRROR
        | SC_CAPABILITY_BIT_TRANSPORT_TCP;

    bool valid = true;
    valid &= require(receiver.apiVersion == 1 && source.apiVersion == 1
                         && runtime.apiVersion == 1,
                     "composition API version mismatch");
    valid &= require(receiver.edition
                         == superconnect::WindowsProductEdition::windowsLinuxDevelopmentInternal
                         && receiver.internalTest,
                     "development identity must remain explicit and internal");
    valid &= require(receiver.authorizedCapabilities == receiverCapabilities
                         && !receiver.supportsInputReturn,
                     "receiver must be Mirror-only, TCP and view-only");
    valid &= require(source.authorizedCapabilities == sourceCapabilities,
                     "source must retain Mirror-only TCP media-host capability");
    const auto& receiverIntent = receiver.capabilityIntentProductProfile;
    valid &= require(receiverIntent.local_role_bits == SC_COLLABORATION_INTENT_BIT_ROLE_SINK
                         && receiverIntent.source_topology_bits
                             == SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR
                         && receiverIntent.sink_presentation_bits
                             == SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED
                         && receiverIntent.input_policy_bits
                             == SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY
                         && receiverIntent.transport_preference_bits
                             == SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE
                         && receiverIntent.topology_bits
                             == SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT,
                     "receiver profile must be Mirror/Windowed/TCP/view-only");
    const auto& sourceIntent = source.capabilityIntentProductProfile;
    valid &= require(sourceIntent.local_role_bits == SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE
                         && sourceIntent.source_topology_bits
                             == SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR
                         && sourceIntent.sink_presentation_bits
                             == SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED
                         && sourceIntent.input_policy_bits
                             == SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY
                         && sourceIntent.transport_preference_bits
                             == SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE
                         && sourceIntent.topology_bits
                             == SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT,
                     "source profile must be Mirror/Windowed/TCP/view-only");
    valid &= require(
        std::wstring_view(receiver.productName)
                == L"Superconnect Windows-Linux Development (Internal)"
            && std::wstring_view(receiver.originalFilename)
                == L"superconnect-windows-linux-development-internal.exe"
            && std::wstring_view(receiver.windowClassName)
                == L"SuperconnectWindowsLinuxDevelopmentInternalWindow",
        "visible executable or window identity mismatch");
    valid &= require(runtime.authorization
                             == superconnect::WindowsProductAuthorization::windowsLinuxDevelopmentInternal
                         && std::wstring_view(runtime.peerSettingsRegistryPath)
                             == L"Software\\Superconnect\\Internal\\WindowsLinuxDevelopment"
                         && std::wstring_view(runtime.peerSettingsValueName) == L"PeerId"
                         && std::wstring_view(runtime.peerCredentialDirectory)
                             == L"Superconnect\\Internal\\WindowsLinuxDevelopment\\Peers"
                         && std::wstring_view(runtime.singleInstanceMutexName)
                             == L"Local\\Superconnect.Internal.WindowsLinuxDevelopment.SingleInstance.v1",
                     "development peer/key/app namespace mismatch");
    valid &= require(runtime.receiverPort == 8890 && runtime.receiverLoopbackOnly,
                     "development Receiver must bind only loopback TCP 8890");
    valid &= require(sc_windows_product_composition_api_v1() == 1
                         && sc_windows_windows_linux_development_internal_composition_v1() == 1,
                     "development composition marker mismatch");

    return valid ? 0 : 1;
}
