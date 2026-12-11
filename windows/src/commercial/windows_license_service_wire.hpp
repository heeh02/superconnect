#pragma once

#include <array>
#include <cstdint>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <vector>

namespace superconnect {

inline constexpr char kWindowsLicenseHTTPContract[] = "SC-LICENSE-HTTP-v1";
inline constexpr std::size_t kWindowsLicenseMaximumTokenBytes = 4'096;

enum class WindowsCommercialDeviceOperation : std::uint8_t {
    enroll = 1,
    refresh = 2,
};

struct WindowsCommercialDeviceChallenge final {
    WindowsCommercialDeviceOperation operation;
    std::string audience;
    std::string challengeId;
    std::array<std::uint8_t, 32> nonce{};
    std::uint64_t expiresAtUnixSeconds = 0;
    std::uint64_t authenticatedServerTimeUnixSeconds = 0;
};

struct WindowsCommercialPaymentVerification final {
    bool verified = false;
    bool changed = false;
    std::uint64_t authenticatedServerTimeUnixSeconds = 0;
};

struct WindowsCommercialEnrollmentReceipt final {
    std::array<std::uint8_t, 32> deviceKeyThumbprint{};
    bool changed = false;
    std::uint64_t authenticatedServerTimeUnixSeconds = 0;
};

struct WindowsCommercialGrantResponse final {
    std::vector<std::uint8_t> token;
    std::uint64_t authenticatedServerTimeUnixSeconds = 0;
};

struct WindowsCommercialDeviceProof final {
    std::string challengeId;
    std::vector<std::uint8_t> publicKeySEC1;
    std::vector<std::uint8_t> signatureDER;
};

[[nodiscard]] std::optional<std::string> windows_base64url_encode(
    std::span<const std::uint8_t> value
);
[[nodiscard]] std::optional<std::vector<std::uint8_t>> windows_base64url_decode(
    std::string_view value,
    std::size_t exactBytes
);

[[nodiscard]] std::optional<std::string> windows_store_verification_json(
    std::string_view transactionId
);
[[nodiscard]] std::optional<std::string> windows_device_challenge_json(
    WindowsCommercialDeviceOperation operation,
    std::string_view audience
);
[[nodiscard]] std::optional<std::string> windows_device_proof_json(
    const WindowsCommercialDeviceProof& proof
);

[[nodiscard]] std::optional<WindowsCommercialPaymentVerification>
parse_windows_payment_verification(std::string_view json);
[[nodiscard]] std::optional<WindowsCommercialDeviceChallenge>
parse_windows_device_challenge(
    std::string_view json,
    WindowsCommercialDeviceOperation expectedOperation,
    std::string_view expectedAudience
);
[[nodiscard]] std::optional<WindowsCommercialEnrollmentReceipt>
parse_windows_device_enrollment(std::string_view json);
[[nodiscard]] std::optional<WindowsCommercialGrantResponse>
parse_windows_grant_response(std::string_view json);

/// Builds the exact bytes signed by the Windows CNG device key for SC-DEVICE-PROOF-v1.
[[nodiscard]] std::optional<std::vector<std::uint8_t>> windows_device_proof_message(
    const WindowsCommercialDeviceChallenge& challenge,
    std::span<const std::uint8_t> publicKeySEC1
);

}  // namespace superconnect
