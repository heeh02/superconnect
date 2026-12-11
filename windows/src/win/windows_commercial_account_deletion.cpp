#include "win/windows_commercial_account_deletion.hpp"

#include "win/windows_commercial_composition.hpp"

#include <chrono>
#include <cstddef>
#include <string>
#include <utility>

namespace superconnect {
namespace {

std::uint64_t unix_now_for_account_deletion() noexcept {
    const auto now = std::chrono::system_clock::now().time_since_epoch();
    const auto seconds = std::chrono::duration_cast<std::chrono::seconds>(now).count();
    return seconds > 0 ? static_cast<std::uint64_t>(seconds) : 0;
}

void wipe_account_deletion_secret(std::string& value) noexcept {
    if (!value.empty()) {
        auto* bytes = reinterpret_cast<volatile unsigned char*>(value.data());
        for (std::size_t index = 0; index < value.size(); ++index) bytes[index] = 0;
    }
    value.clear();
    value.shrink_to_fit();
}

}  // namespace

bool windows_account_deletion_response_accepted(
    const WindowsCommercialHTTPResult& result
) noexcept {
    return result.success && result.status == 204U && result.body.empty();
}

WindowsAccountDeletionCompletionResult apply_windows_account_deletion_completion(
    EmailActivationClient& activation,
    ActivationOperation operation,
    const WindowsCommercialHTTPResult& result,
    const std::function<bool()>& clearLocalAccountData
) {
    if (!windows_account_deletion_response_accepted(result)) {
        return {
            .currentOperationHandled = activation.fail_account_deletion(operation),
            .cleanupComplete = false,
        };
    }
    if (!clearLocalAccountData
        || !activation.claim_account_deletion_completion(operation)) {
        return {};
    }
    const bool cleanupComplete = clearLocalAccountData();
    activation.finish_account_deletion(operation);
    return {
        .currentOperationHandled = true,
        .cleanupComplete = cleanupComplete,
    };
}

bool WindowsCommercialRuntimeAccountOwner::accept_grant(
    std::span<const std::uint8_t> token,
    std::uint64_t trustedServerTime,
    bool proofAccepted,
    const AcceptGrantEffect& effect
) {
    std::scoped_lock lock(mutex_);
    return !accountDeleted_ && effect
        && effect(token, trustedServerTime, proofAccepted);
}

void WindowsCommercialRuntimeAccountOwner::complete_account_deletion(
    const std::function<void()>& effect
) {
    std::scoped_lock lock(mutex_);
    accountDeleted_ = true;
    if (effect) effect();
}

bool WindowsCommercialRuntimeAccountOwner::account_deleted() const noexcept {
    std::scoped_lock lock(mutex_);
    return accountDeleted_;
}

bool WindowsCommercialComposition::delete_account() {
    if (stopped_ || runtime_selected() || !configuration_.configured()) return false;
    const auto operation = activation_.begin_account_deletion();
    if (!operation.valid()) return false;
    auto bearer = activation_.account_bearer(unix_now_for_account_deletion());
    if (!bearer) {
        static_cast<void>(activation_.fail_account_deletion(operation));
        notify_state_changed();
        return false;
    }
    {
        std::scoped_lock lock(flowMutex_);
        accountDeletionInFlight_ = true;
    }
    const auto started = http_.start_post(
        kWindowsAccountDeletionPath,
        std::move(*bearer),
        std::string(kWindowsAccountDeletionBody),
        kWindowsAccountDeletionBody.size(),
        1,
        204,
        [this, operation](WindowsCommercialHTTPResult result) {
            account_deletion_completed(operation, std::move(result));
        }
    );
    if (!started) {
        {
            std::scoped_lock lock(flowMutex_);
            accountDeletionInFlight_ = false;
        }
        static_cast<void>(activation_.fail_account_deletion(operation));
    }
    notify_state_changed();
    return started;
}

void WindowsCommercialComposition::account_deletion_completed(
    ActivationOperation operation,
    WindowsCommercialHTTPResult result
) {
    const auto completion = apply_windows_account_deletion_completion(
        activation_,
        operation,
        result,
        [this] { return clear_local_account_data_after_delete(); }
    );
    if (completion.currentOperationHandled) {
        std::scoped_lock lock(flowMutex_);
        accountDeletionInFlight_ = false;
    }
    wipe_account_deletion_secret(result.body);
    notify_state_changed();
}

bool WindowsCommercialComposition::clear_local_account_data_after_delete() noexcept {
    auto cleanup = windows_commercial_access().begin_account_deletion_cleanup();
    if (!cleanup.fencePersisted) return false;
    bool checkoutReferenceCleared = false;
    {
        std::scoped_lock lock(flowMutex_);
        checkoutReferenceCleared = windows_clear_checkout_reference();
        if (pendingTransactionId_) wipe_account_deletion_secret(*pendingTransactionId_);
        pendingTransactionId_.reset();
        checkoutOperation_.reset();
        paymentOperation_.reset();
        trustedServerTime_ = 0;
    }
    return windows_commercial_access().finish_account_deletion_cleanup(
        cleanup, checkoutReferenceCleared);
}

}  // namespace superconnect
