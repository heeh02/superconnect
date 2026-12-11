#pragma once

#include "commercial/email_activation.hpp"
#include "win/windows_commercial_http.hpp"

#include <functional>
#include <cstdint>
#include <mutex>
#include <span>
#include <string_view>

namespace superconnect {

inline constexpr std::string_view kWindowsAccountDeletionPath = "/v1/account/delete";
inline constexpr std::string_view kWindowsAccountDeletionBody = R"({"confirm":true})";

[[nodiscard]] bool windows_account_deletion_response_accepted(
    const WindowsCommercialHTTPResult& result
) noexcept;

struct WindowsAccountDeletionCompletionResult final {
    bool currentOperationHandled = false;
    bool cleanupComplete = false;
};

/// Serializes the two native SDK workers at the only irreversible account boundary. A deletion
/// that wins this lock permanently rejects grants from the old access client; a grant already
/// inside its effect completes first and is then cleared by deletion.
class WindowsCommercialRuntimeAccountOwner final {
public:
    using AcceptGrantEffect = std::function<bool(
        std::span<const std::uint8_t>, std::uint64_t, bool)>;

    [[nodiscard]] bool accept_grant(
        std::span<const std::uint8_t> token,
        std::uint64_t trustedServerTime,
        bool proofAccepted,
        const AcceptGrantEffect& effect
    );
    void complete_account_deletion(const std::function<void()>& effect);
    [[nodiscard]] bool account_deleted() const noexcept;

private:
    mutable std::mutex mutex_;
    bool accountDeleted_ = false;
};

[[nodiscard]] WindowsAccountDeletionCompletionResult
apply_windows_account_deletion_completion(
    EmailActivationClient& activation,
    ActivationOperation operation,
    const WindowsCommercialHTTPResult& result,
    const std::function<bool()>& clearLocalAccountData
);

}  // namespace superconnect
