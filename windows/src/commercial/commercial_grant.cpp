#include "commercial/commercial_grant.hpp"

#include "superconnect_commercial.h"

namespace superconnect {

bool commercial_verifier_available() {
    return sc_commercial_grant_verify_v1(
        nullptr, 0, nullptr, 0, nullptr, 0, nullptr, 0, nullptr, 0, 0, 0, nullptr
    ) == SC_COMMERCIAL_STATUS_NULL_POINTER;
}

std::optional<CommercialVerifiedGrant> verify_commercial_grant(
    std::span<const std::uint8_t> token,
    std::span<const std::uint8_t> publicKeySec1,
    std::string_view issuer,
    std::string_view audience,
    const std::array<std::uint8_t, 32>& deviceThumbprint,
    std::uint64_t wallClock,
    std::uint64_t trustedServerTime
) {
    ScCommercialVerifiedGrantV1 output{};
    const auto status = sc_commercial_grant_verify_v1(
        token.data(), token.size(), publicKeySec1.data(), publicKeySec1.size(),
        reinterpret_cast<const std::uint8_t*>(issuer.data()), issuer.size(),
        reinterpret_cast<const std::uint8_t*>(audience.data()), audience.size(),
        deviceThumbprint.data(), deviceThumbprint.size(), wallClock, trustedServerTime, &output
    );
    if (status != SC_COMMERCIAL_STATUS_OK) return std::nullopt;
    CommercialRuntimeGrant grant;
    if (output.grant == SC_COMMERCIAL_GRANT_SUPPORTER) {
        grant = CommercialRuntimeGrant::supporter;
    } else if (output.grant == SC_COMMERCIAL_GRANT_ALL_DEVICE) {
        grant = CommercialRuntimeGrant::allDevice;
    } else {
        return std::nullopt;
    }
    return CommercialVerifiedGrant{
        grant,
        output.validity == SC_COMMERCIAL_VALIDITY_OFFLINE_GRACE,
        output.issued_at_unix_seconds,
        output.expires_at_unix_seconds,
        output.offline_grace_until_unix_seconds,
        output.grant_version,
    };
}

}  // namespace superconnect
