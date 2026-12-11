#pragma once

#include "core/capability_intent_profile_v2_wire.hpp"

#include <cstdint>

#if defined(_WIN32)
#define SC_WINDOWS_PRODUCT_EXPORT __declspec(dllexport)
#else
#define SC_WINDOWS_PRODUCT_EXPORT
#endif

namespace superconnect {

enum class WindowsProductEdition : std::uint8_t {
    standard = 1,
    windowsLinuxDevelopmentInternal = 2,
};

enum class WindowsProductAuthorization : std::uint8_t {
    commercial = 1,
    g1MacPeerInternal = 2,
    windowsLinuxDevelopmentInternal = 3,
};

/// Physical executable composition. Only authorized capability bits cross into the generic core;
/// product identity and entitlement boundaries remain in the Windows driver.
struct WindowsProductComposition {
    std::uint32_t apiVersion;
    WindowsProductEdition edition;
    std::uint64_t authorizedCapabilities;
    capability_intent_profile_v2_wire::CapabilityIntentProfileV2Axes
        capabilityIntentProductProfile;
    bool supportsInputReturn;
    bool internalTest;
    const wchar_t* productName;
    const wchar_t* windowClassName;
    const wchar_t* originalFilename;
};

/// Target-bound native authorization, listener and storage identity. Internal compositions are
/// compiled only into their separately opt-in executables; Standard keeps its commercial gate.
struct WindowsProductRuntimeComposition {
    std::uint32_t apiVersion;
    WindowsProductAuthorization authorization;
    const wchar_t* peerSettingsRegistryPath;
    const wchar_t* peerSettingsValueName;
    const wchar_t* peerCredentialDirectory;
    std::uint16_t receiverPort;
    bool receiverLoopbackOnly;
    const wchar_t* singleInstanceMutexName;
};

/// Source is a second role inside the same Standard product, not another edition. Its profile is
/// intentionally narrower than the Receiver profile and is admitted only by product composition.
struct WindowsSourceProductComposition {
    std::uint32_t apiVersion;
    std::uint64_t authorizedCapabilities;
    capability_intent_profile_v2_wire::CapabilityIntentProfileV2Axes
        capabilityIntentProductProfile;
};

const WindowsProductComposition& windows_product_composition() noexcept;
const WindowsSourceProductComposition& windows_source_product_composition() noexcept;
const WindowsProductRuntimeComposition& windows_product_runtime_composition() noexcept;

}  // namespace superconnect

extern "C" SC_WINDOWS_PRODUCT_EXPORT std::uint32_t
sc_windows_product_composition_api_v1() noexcept;
extern "C" SC_WINDOWS_PRODUCT_EXPORT std::uint32_t
sc_windows_standard_composition_v1() noexcept;
extern "C" SC_WINDOWS_PRODUCT_EXPORT std::uint32_t
sc_windows_g1_mac_peer_internal_composition_v1() noexcept;
extern "C" SC_WINDOWS_PRODUCT_EXPORT std::uint32_t
sc_windows_windows_linux_development_internal_composition_v1() noexcept;
