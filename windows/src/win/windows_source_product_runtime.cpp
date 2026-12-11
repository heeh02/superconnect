#include "win/windows_source_product_runtime.hpp"

#ifdef _WIN32

#include "product/windows_product_composition.hpp"
#include "win/cng_source_authenticator.hpp"
#include "win/windows_product_admission.hpp"
#include "win/windows_receiver_identity.hpp"

#include "superconnect_capability.h"
#include "superconnect_collaboration_intent.h"

#include <memory>
#include <utility>

namespace superconnect {
namespace {

bool source_profile_supported(const WindowsSourceProductComposition& source) noexcept {
    constexpr std::uint64_t capabilities = SC_CAPABILITY_BIT_MEDIA_HOST
        | SC_CAPABILITY_BIT_PROJECTION_MIRROR
        | SC_CAPABILITY_BIT_TRANSPORT_TCP;
    const auto& intent = source.capabilityIntentProductProfile;
    return source.apiVersion == 1
        && source.authorizedCapabilities == capabilities
        && intent.local_role_bits == SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE
        && intent.source_topology_bits == SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR
        && intent.sink_presentation_bits == SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED
        && intent.input_policy_bits == SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY
        && intent.transport_preference_bits
            == SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE
        && intent.topology_bits == SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT;
}

}  // namespace

std::unique_ptr<WindowsSourceRuntime> make_windows_source_product_runtime(
    WindowsSourceRuntimeCallbacks callbacks
) {
    const auto& source = windows_source_product_composition();
    if (!source_profile_supported(source)) return nullptr;
    const auto& runtime = windows_product_runtime_composition();
    if (runtime.apiVersion != 1 || runtime.peerSettingsRegistryPath == nullptr
        || runtime.peerSettingsValueName == nullptr
        || runtime.peerCredentialDirectory == nullptr) return nullptr;
    auto peerId = windows_stable_peer_id(
        runtime.peerSettingsRegistryPath, runtime.peerSettingsValueName);
    if (peerId.empty()) return nullptr;

    WindowsSourceRuntimeConfig config;
    config.localPeerId = peerId;
    config.deviceName = windows_device_name();
    config.videoConfig = SourceVideoConfig{1920, 1080, 60, 1};
    config.authenticator = std::make_shared<CngSourceAuthenticator>(
        peerId, runtime.peerCredentialDirectory);
    config.allDeviceAuthorized = windows_source_product_authorized;
    config.callbacks = std::move(callbacks);
    return std::make_unique<WindowsSourceRuntime>(std::move(config));
}

}  // namespace superconnect

#endif
