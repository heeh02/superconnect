#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace superconnect {

inline constexpr char kWindowsCommercialAudience[] = "com.superconnect.windows";

struct WindowsCommercialServiceConfiguration final {
    std::string serviceOrigin;
    std::string issuer;
    std::string audience;
    std::vector<std::uint8_t> verificationKeySEC1;

    [[nodiscard]] bool configured() const noexcept;
};

/// Loads the non-secret deployment configuration beside the executable. Missing configuration is
/// a hard lock; it is never replaced by a test key, example endpoint or local entitlement.
[[nodiscard]] WindowsCommercialServiceConfiguration
windows_commercial_service_configuration();

}  // namespace superconnect
