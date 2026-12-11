#pragma once

#include "commercial/email_activation.hpp"
#include "commercial/windows_checkout_callback.hpp"
#include "commercial/windows_license_service_wire.hpp"
#include "win/windows_commercial_account_deletion.hpp"
#include "win/windows_commercial_access.hpp"
#include "win/windows_commercial_configuration.hpp"
#include "win/windows_commercial_http.hpp"
#include "win/windows_commercial_runtime.hpp"
#include "win/windows_commercial_storage.hpp"

#include <cstdint>
#include <functional>
#include <mutex>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace superconnect {

/// Windows Standard composition root for account activation, approved direct checkout, provider
/// verification and device-bound signed-grant authorization. Every network operation is started
/// asynchronously and every completion is fenced by EmailActivationClient or the grant verifier.
class WindowsCommercialComposition final {
public:
    explicit WindowsCommercialComposition(WindowsCommercialServiceConfiguration configuration);
    ~WindowsCommercialComposition();

    WindowsCommercialComposition(const WindowsCommercialComposition&) = delete;
    WindowsCommercialComposition& operator=(const WindowsCommercialComposition&) = delete;

    void set_state_changed(std::function<void()> callback);
    [[nodiscard]] EmailActivationClient& activation() noexcept { return activation_; }
    [[nodiscard]] const WindowsCommercialServiceConfiguration& configuration() const noexcept {
        return configuration_;
    }
    [[nodiscard]] bool runtime_selected() const noexcept;
    [[nodiscard]] bool runtime_available() const noexcept;
    [[nodiscard]] bool management_runtime_available() const noexcept;

    [[nodiscard]] bool restore_cached_grant();
    [[nodiscard]] bool request_email_code(std::string_view email);
    [[nodiscard]] bool verify_email_code(CodeBuffer code);
    [[nodiscard]] bool open_checkout();
    [[nodiscard]] bool restore_existing_purchase();
    [[nodiscard]] bool manage_account();
    [[nodiscard]] bool delete_account();
    [[nodiscard]] bool consume_checkout_callback(std::string_view callback);
    [[nodiscard]] bool consume_checkout_callback_wide(std::wstring_view callback);
    void commercial_runtime_foreground_returned();
    [[nodiscard]] bool open_pending_runtime_hosted_url();

    void shutdown() noexcept;

private:
    [[nodiscard]] bool start_email_code(
        ActivationOperation operation,
        std::string_view body,
        EmailActivationCompletion completion,
        bool verification
    );
    [[nodiscard]] bool start_checkout(ActivationOperation operation);
    void start_payment_if_ready();
    void payment_completed(
        ActivationOperation operation,
        WindowsCommercialHTTPResult result
    );
    void start_device_challenge(
        ActivationOperation operation,
        WindowsCommercialDeviceOperation deviceOperation
    );
    void device_challenge_completed(
        ActivationOperation operation,
        WindowsCommercialDeviceOperation deviceOperation,
        WindowsCommercialHTTPResult result
    );
    void device_enrollment_completed(
        ActivationOperation operation,
        WindowsCommercialDeviceOperation deviceOperation,
        WindowsCommercialHTTPResult result
    );
    void grant_refresh_completed(
        ActivationOperation operation,
        WindowsCommercialHTTPResult result
    );
    void account_deletion_completed(
        ActivationOperation operation,
        WindowsCommercialHTTPResult result
    );
    [[nodiscard]] bool clear_local_account_data_after_delete() noexcept;
    void configure_runtime_selection();
    void fail_current_operation() noexcept;
    void notify_state_changed();

    WindowsCommercialServiceConfiguration configuration_;
    WindowsCommercialHTTP http_;
    EmailActivationClient activation_;
    WindowsCommercialRuntimeSelection runtimeSelection_ =
        WindowsCommercialRuntimeSelection::absent;
    WindowsCommercialRuntimeAccountOwner runtimeAccountOwner_;
    std::unique_ptr<WindowsCommercialRuntime> runtime_;
    std::unique_ptr<WindowsCommercialRuntime> managementRuntime_;
    std::function<void()> stateChanged_;
    std::mutex flowMutex_;
    std::optional<std::string> pendingTransactionId_;
    std::optional<ActivationOperation> checkoutOperation_;
    std::optional<ActivationOperation> paymentOperation_;
    std::uint64_t trustedServerTime_ = 0;
    bool accountDeletionInFlight_ = false;
    bool stopped_ = false;
};

WindowsCommercialComposition& windows_commercial_composition();

}  // namespace superconnect
