#pragma once

#include <array>
#include <cstdint>
#include <optional>
#include <span>
#include <string_view>

namespace superconnect {

class WindowsCommercialAccess;

enum class CommercialRuntimeGrant : std::uint32_t { supporter = 1, allDevice = 2 };

struct CommercialVerifiedGrant {
    CommercialRuntimeGrant grant;
    bool offlineGrace;
    std::uint64_t issuedAt;
    std::uint64_t expiresAt;
    std::uint64_t graceUntil;
    std::uint64_t version;
};

/// A capability-free receipt that can only be constructed by the Windows commercial
/// verifier. Email activation consumes this receipt; it cannot be created by a checkout
/// callback, an email-code response or a registry value.
class CommercialGrantAuthorization final {
public:
    CommercialGrantAuthorization(const CommercialGrantAuthorization&) = default;
    CommercialGrantAuthorization& operator=(const CommercialGrantAuthorization&) = default;
    CommercialGrantAuthorization(CommercialGrantAuthorization&&) noexcept = default;
    CommercialGrantAuthorization& operator=(CommercialGrantAuthorization&&) noexcept = default;

    [[nodiscard]] const CommercialVerifiedGrant& verified() const noexcept { return grant_; }

private:
    explicit CommercialGrantAuthorization(CommercialVerifiedGrant grant) noexcept
        : grant_(grant) {}

    CommercialVerifiedGrant grant_{};
    friend class WindowsCommercialAccess;
};

bool commercial_verifier_available();

std::optional<CommercialVerifiedGrant> verify_commercial_grant(
    std::span<const std::uint8_t> token,
    std::span<const std::uint8_t> publicKeySec1,
    std::string_view issuer,
    std::string_view audience,
    const std::array<std::uint8_t, 32>& deviceThumbprint,
    std::uint64_t wallClock,
    std::uint64_t trustedServerTime
);

}  // namespace superconnect
