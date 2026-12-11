#include "win/windows_commercial_composition.hpp"

#include "win/windows_commercial_fence.hpp"

#include <algorithm>
#include <array>
#include <chrono>
#include <climits>
#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#ifdef _WIN32
#include <shellapi.h>
#include <windows.h>
#endif

namespace superconnect {
namespace {

std::uint64_t unix_now_for_composition() noexcept {
    const auto now = std::chrono::system_clock::now().time_since_epoch();
    const auto seconds = std::chrono::duration_cast<std::chrono::seconds>(now).count();
    return seconds > 0 ? static_cast<std::uint64_t>(seconds) : 0;
}

void wipe(std::string& value) noexcept {
    if (!value.empty()) {
        auto* bytes = reinterpret_cast<volatile unsigned char*>(value.data());
        for (std::size_t index = 0; index < value.size(); ++index) bytes[index] = 0;
    }
    value.clear();
    value.shrink_to_fit();
}

#ifdef _WIN32

std::optional<std::string> wide_to_utf8(std::wstring_view value) {
    if (value.empty() || value.size() > static_cast<std::size_t>(INT_MAX)) return std::nullopt;
    const int count = WideCharToMultiByte(
        CP_UTF8, WC_ERR_INVALID_CHARS, value.data(), static_cast<int>(value.size()),
        nullptr, 0, nullptr, nullptr);
    if (count <= 0) return std::nullopt;
    std::string result(static_cast<std::size_t>(count), '\0');
    if (WideCharToMultiByte(
            CP_UTF8, WC_ERR_INVALID_CHARS, value.data(), static_cast<int>(value.size()),
            result.data(), count, nullptr, nullptr) != count) return std::nullopt;
    return result;
}

#endif

}  // namespace

WindowsCommercialComposition::WindowsCommercialComposition(
    WindowsCommercialServiceConfiguration configuration
) : configuration_(std::move(configuration)),
    http_(configuration_.serviceOrigin),
    activation_(EmailActivationEffects{
        .sendEmailCodeRequest = {},
        .sendEmailCodeVerification = {},
        .sendEmailCodeRequestAsync = [this](
            ActivationOperation operation,
            std::string_view body,
            EmailActivationCompletion completion
        ) {
            return start_email_code(operation, body, std::move(completion), false);
        },
        .sendEmailCodeVerificationAsync = [this](
            ActivationOperation operation,
            std::string_view body,
            EmailActivationCompletion completion
        ) {
            return start_email_code(operation, body, std::move(completion), true);
        },
        .openApprovedDirectCheckout = [this](ActivationOperation operation) {
            return start_checkout(operation);
        },
    }) {
    configure_runtime_selection();
}

WindowsCommercialComposition::~WindowsCommercialComposition() {
    shutdown();
}

void WindowsCommercialComposition::set_state_changed(std::function<void()> callback) {
    std::scoped_lock lock(flowMutex_);
    stateChanged_ = std::move(callback);
    if (runtime_) runtime_->set_state_changed(stateChanged_);
    if (managementRuntime_) managementRuntime_->set_state_changed(stateChanged_);
}

bool WindowsCommercialComposition::restore_cached_grant() {
    if (runtime_selected()) return windows_commercial_access_authorized();
    if (stopped_ || !configuration_.configured()) return false;
    const bool restored = windows_commercial_access_restore();
    notify_state_changed();
    return restored;
}

bool WindowsCommercialComposition::request_email_code(std::string_view email) {
    if (stopped_ || runtime_selected()) return false;
    const auto operation = activation_.request_email_code(email);
    notify_state_changed();
    return operation.valid();
}

bool WindowsCommercialComposition::verify_email_code(CodeBuffer code) {
    if (stopped_ || runtime_selected()) {
        code.clear();
        return false;
    }
    const auto operation = activation_.verify_email_code(std::move(code), unix_now_for_composition());
    notify_state_changed();
    return operation.valid();
}

bool WindowsCommercialComposition::open_checkout() {
    if (runtime_selected()) {
        return !stopped_ && runtime_
            && runtime_->request(WindowsCommercialRuntimeCommand::ensureAccess);
    }
    const auto snapshot = activation_.snapshot();
    if (stopped_ || snapshot.state != EmailActivationState::accountAuthenticated) return false;
    const auto operation = activation_.open_approved_direct_checkout();
    notify_state_changed();
    return operation.valid();
}

bool WindowsCommercialComposition::restore_existing_purchase() {
    if (runtime_selected()) {
        return !stopped_ && runtime_
            && runtime_->request(WindowsCommercialRuntimeCommand::restoreAccess);
    }
    if (stopped_) return false;
    if (activation_.snapshot().state != EmailActivationState::accountAuthenticated
        || !activation_.begin_payment_or_restore()
        || !activation_.begin_device_enrollment()) return false;
    {
        std::scoped_lock lock(flowMutex_);
        pendingTransactionId_.reset();
        checkoutOperation_.reset();
    }
    start_device_challenge(
        activation_.snapshot().operation, WindowsCommercialDeviceOperation::enroll);
    notify_state_changed();
    return true;
}

bool WindowsCommercialComposition::consume_checkout_callback(std::string_view callback) {
    if (runtime_selected()) return false;
    auto transaction = parse_windows_checkout_transaction(callback);
    if (!transaction) return false;
    EmailActivationSnapshot snapshot;
    std::optional<ActivationOperation> checkoutOperation;
    {
        std::scoped_lock lock(flowMutex_);
        if (stopped_) {
            wipe(*transaction);
            return false;
        }
        snapshot = activation_.snapshot();
        checkoutOperation = checkoutOperation_;
        const bool accountDeletionFenced = windows_commercial_access()
            .snapshot().accountDeletionFenced;
        if (!windows_checkout_callback_may_persist(
                accountDeletionInFlight_, accountDeletionFenced,
                checkoutOperation, snapshot)) {
            wipe(*transaction);
            return false;
        }
        static_cast<void>(windows_store_checkout_reference(*transaction));
        pendingTransactionId_ = *transaction;
    }
    wipe(*transaction);
    if (snapshot.state == EmailActivationState::openingDirectCheckout
        && checkoutOperation && *checkoutOperation == snapshot.operation) {
        static_cast<void>(activation_.observe_direct_checkout_return(snapshot.operation));
    }
    start_payment_if_ready();
    notify_state_changed();
    return true;
}

bool WindowsCommercialComposition::consume_checkout_callback_wide(std::wstring_view callback) {
#ifdef _WIN32
    const auto utf8 = wide_to_utf8(callback);
    return utf8 && consume_checkout_callback(*utf8);
#else
    static_cast<void>(callback);
    return false;
#endif
}

bool WindowsCommercialComposition::start_email_code(
    ActivationOperation operation,
    std::string_view body,
    EmailActivationCompletion completion,
    bool verification
) {
    if (!configuration_.configured() || !completion) return false;
    std::string requestBody(body);
    const std::string path = verification
        ? "/v1/account/email/session" : "/v1/account/email/code";
    const auto started = http_.start_post(
        path, {}, std::move(requestBody), 1'024, 4'096,
        verification ? 200U : 202U,
        [this, operation, completion = std::move(completion)](
            WindowsCommercialHTTPResult result
        ) mutable {
            completion(operation, result.success ? std::move(result.body) : std::string{});
            if (activation_.snapshot().state == EmailActivationState::accountAuthenticated) {
                start_payment_if_ready();
            }
            notify_state_changed();
        }
    );
    return started;
}

bool WindowsCommercialComposition::start_checkout(ActivationOperation operation) {
    if (!configuration_.configured()) return false;
    {
        std::scoped_lock lock(flowMutex_);
        checkoutOperation_ = operation;
    }
    const std::string checkoutURL = configuration_.serviceOrigin + "/checkout";
#ifdef _WIN32
    const int count = MultiByteToWideChar(
        CP_UTF8, MB_ERR_INVALID_CHARS, checkoutURL.data(),
        static_cast<int>(checkoutURL.size()), nullptr, 0);
    if (count <= 0) return false;
    std::wstring wide(static_cast<std::size_t>(count), L'\0');
    if (MultiByteToWideChar(
            CP_UTF8, MB_ERR_INVALID_CHARS, checkoutURL.data(),
            static_cast<int>(checkoutURL.size()), wide.data(), count) != count) return false;
    const bool opened = reinterpret_cast<std::intptr_t>(ShellExecuteW(
        nullptr, L"open", wide.c_str(), nullptr, nullptr, SW_SHOWNORMAL)) > 32;
#else
    const bool opened = false;
#endif
    if (!opened) {
        std::scoped_lock lock(flowMutex_);
        checkoutOperation_.reset();
    }
    return opened;
}

void WindowsCommercialComposition::start_payment_if_ready() {
    if (stopped_) return;
    auto snapshot = activation_.snapshot();
    if (snapshot.state == EmailActivationState::accountAuthenticated) {
        std::optional<std::string> pending;
        {
            std::scoped_lock lock(flowMutex_);
            pending = pendingTransactionId_;
        }
        if (!pending || !activation_.begin_payment_or_restore()) return;
        snapshot = activation_.snapshot();
    } else if (snapshot.state == EmailActivationState::openingDirectCheckout) {
        return;
    }
    if (snapshot.state != EmailActivationState::verifyingPaymentOrRestore
        || !snapshot.sessionPresent) return;
    std::string transaction;
    {
        std::scoped_lock lock(flowMutex_);
        if (paymentOperation_ && *paymentOperation_ == snapshot.operation) return;
        if (!pendingTransactionId_) return;
        paymentOperation_ = snapshot.operation;
        transaction = *pendingTransactionId_;
    }
    const auto body = windows_store_verification_json(transaction);
    if (!body) {
        wipe(transaction);
        fail_current_operation();
        return;
    }
    const auto bearer = activation_.account_bearer(unix_now_for_composition());
    if (!bearer) {
        wipe(transaction);
        fail_current_operation();
        return;
    }
    const auto started = http_.start_post(
        "/v1/store/verify", *bearer, *body, 8'192, 4'096, 200,
        [this, operation = snapshot.operation](WindowsCommercialHTTPResult result) {
            payment_completed(operation, std::move(result));
        }
    );
    wipe(transaction);
    if (!started) fail_current_operation();
}

void WindowsCommercialComposition::payment_completed(
    ActivationOperation operation,
    WindowsCommercialHTTPResult result
) {
    const auto payment = result.success ? parse_windows_payment_verification(result.body) : std::nullopt;
    wipe(result.body);
    if (!payment || !payment->verified || activation_.snapshot().operation != operation
        || !activation_.begin_device_enrollment()) {
        fail_current_operation();
        return;
    }
    {
        std::scoped_lock lock(flowMutex_);
        trustedServerTime_ = std::max(trustedServerTime_, payment->authenticatedServerTimeUnixSeconds);
        paymentOperation_.reset();
    }
    start_device_challenge(
        activation_.snapshot().operation, WindowsCommercialDeviceOperation::enroll);
    notify_state_changed();
}

void WindowsCommercialComposition::start_device_challenge(
    ActivationOperation operation,
    WindowsCommercialDeviceOperation deviceOperation
) {
    const auto bearer = activation_.account_bearer(unix_now_for_composition());
    const auto body = windows_device_challenge_json(deviceOperation, configuration_.audience);
    if (!bearer || !body) {
        fail_current_operation();
        return;
    }
    const auto started = http_.start_post(
        "/v1/device/challenge", *bearer, *body, 1'024, 4'096, 200,
        [this, operation, deviceOperation](WindowsCommercialHTTPResult result) {
            device_challenge_completed(operation, deviceOperation, std::move(result));
        }
    );
    if (!started) fail_current_operation();
}

void WindowsCommercialComposition::device_challenge_completed(
    ActivationOperation operation,
    WindowsCommercialDeviceOperation deviceOperation,
    WindowsCommercialHTTPResult result
) {
    const auto challenge = result.success
        ? parse_windows_device_challenge(result.body, deviceOperation, configuration_.audience)
        : std::nullopt;
    wipe(result.body);
    if (!challenge || activation_.snapshot().operation != operation) {
        fail_current_operation();
        return;
    }
    const auto proof = windows_platform_sign_device_proof(*challenge);
    const auto body = proof ? windows_device_proof_json(*proof) : std::nullopt;
    const auto bearer = activation_.account_bearer(unix_now_for_composition());
    if (!body || !bearer) {
        fail_current_operation();
        return;
    }
    const char* path = deviceOperation == WindowsCommercialDeviceOperation::enroll
        ? "/v1/device/enroll" : "/v1/grants/refresh";
    const auto started = http_.start_post(
        path, *bearer, *body, 4'096, 8'192, 200,
        [this, operation, deviceOperation](WindowsCommercialHTTPResult response) {
            device_enrollment_completed(operation, deviceOperation, std::move(response));
        }
    );
    if (!started) fail_current_operation();
}

void WindowsCommercialComposition::device_enrollment_completed(
    ActivationOperation operation,
    WindowsCommercialDeviceOperation deviceOperation,
    WindowsCommercialHTTPResult result
) {
    if (deviceOperation == WindowsCommercialDeviceOperation::refresh) {
        grant_refresh_completed(operation, std::move(result));
        return;
    }
    const auto enrollment = result.success
        ? parse_windows_device_enrollment(result.body) : std::nullopt;
    wipe(result.body);
    const auto expected = windows_platform_device_key_thumbprint();
    if (!enrollment || !expected || enrollment->deviceKeyThumbprint != *expected
        || activation_.snapshot().operation != operation
        || !activation_.begin_grant_refresh()) {
        fail_current_operation();
        return;
    }
    {
        std::scoped_lock lock(flowMutex_);
        trustedServerTime_ = std::max(
            trustedServerTime_, enrollment->authenticatedServerTimeUnixSeconds);
    }
    start_device_challenge(
        activation_.snapshot().operation, WindowsCommercialDeviceOperation::refresh);
    notify_state_changed();
}

void WindowsCommercialComposition::grant_refresh_completed(
    ActivationOperation operation,
    WindowsCommercialHTTPResult result
) {
    auto grant = result.success ? parse_windows_grant_response(result.body) : std::nullopt;
    wipe(result.body);
    if (!grant) {
        fail_current_operation();
        return;
    }
    if (activation_.snapshot().operation != operation) {
        windows_commercial_wipe(grant->token);
        fail_current_operation();
        return;
    }
    std::uint64_t trustedTime = grant->authenticatedServerTimeUnixSeconds;
    {
        std::scoped_lock lock(flowMutex_);
        trustedServerTime_ = std::max(trustedServerTime_, trustedTime);
    }
    const auto fence = windows_commercial_fence_owner().issue();
    if (!fence) {
        windows_commercial_wipe(grant->token);
        fail_current_operation();
        return;
    }
    windows_platform_mark_device_proof_completed(*fence);
    const bool accepted = windows_commercial_access().accept_signed_grant(
        *fence, grant->token, unix_now_for_composition(), trustedTime);
    windows_commercial_wipe(grant->token);
    if (!accepted) {
        fail_current_operation();
        return;
    }
    const auto authorization = windows_commercial_access().authorization();
    if (!authorization || !activation_.accept_verified_grant(
            operation, *authorization, unix_now_for_composition())) {
        windows_commercial_access_revoke();
        fail_current_operation();
        return;
    }
    {
        std::scoped_lock lock(flowMutex_);
        pendingTransactionId_.reset();
        checkoutOperation_.reset();
    }
    static_cast<void>(windows_clear_checkout_reference());
    notify_state_changed();
}

void WindowsCommercialComposition::fail_current_operation() noexcept {
    activation_.cancel();
    std::scoped_lock lock(flowMutex_);
    checkoutOperation_.reset();
    paymentOperation_.reset();
}

void WindowsCommercialComposition::notify_state_changed() {
    std::function<void()> callback;
    {
        std::scoped_lock lock(flowMutex_);
        callback = stateChanged_;
    }
    if (callback) {
        try { callback(); } catch (...) {}
    }
}

void WindowsCommercialComposition::shutdown() noexcept {
    {
        std::scoped_lock lock(flowMutex_);
        if (stopped_) return;
        stopped_ = true;
    }
    if (runtime_) runtime_->shutdown();
    if (managementRuntime_) managementRuntime_->shutdown();
    http_.shutdown();
    activation_.cancel();
}

WindowsCommercialComposition& windows_commercial_composition() {
    static WindowsCommercialComposition composition(windows_commercial_service_configuration());
    return composition;
}

EmailActivationClient& windows_email_activation_client() {
    return windows_commercial_composition().activation();
}

}  // namespace superconnect
