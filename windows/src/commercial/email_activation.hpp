#pragma once

#include "commercial/commercial_grant.hpp"

#include <array>
#include <cstddef>
#include <cstdint>
#include <functional>
#include <mutex>
#include <optional>
#include <string>
#include <string_view>
#include <utility>

namespace superconnect {

inline constexpr std::size_t kEmailActivationMaxJsonBytes = 1024;
inline constexpr std::size_t kEmailActivationMaxEmailBytes = 320;
inline constexpr std::size_t kEmailActivationMaxRequestIdBytes = 128;
inline constexpr std::size_t kEmailActivationMaxSessionTokenBytes = 768;
inline constexpr char kEmailActivationContract[] = "SC-EMAIL-ACTIVATION-v1";

struct ActivationOperation final {
    std::uint64_t operation = 0;
    std::uint64_t generation = 0;

    [[nodiscard]] bool valid() const noexcept {
        return operation != 0 && generation != 0;
    }
    friend bool operator==(const ActivationOperation&, const ActivationOperation&) = default;
};

enum class EmailActivationState : std::uint8_t {
    locked,
    requestingEmailCode,
    awaitingEmailCode,
    verifyingEmailCode,
    accountAuthenticated,
    openingDirectCheckout,
    verifyingPaymentOrRestore,
    enrollingDevice,
    refreshingGrant,
    authorized,
    deletingAccount,
};

enum class EmailActivationResponse : std::uint8_t {
    accepted,
    stale,
    invalid,
    unavailable,
};

/// Fixed-size owner for the six-digit code. It is move-only so the client can fence and wipe the
/// caller's temporary without creating accidental string copies. The testing-only zero check is
/// intentionally limited to proving the overwrite contract; it never exposes code contents.
class CodeBuffer final {
public:
    CodeBuffer() = default;
    CodeBuffer(const CodeBuffer&) = delete;
    CodeBuffer& operator=(const CodeBuffer&) = delete;
    CodeBuffer(CodeBuffer&& other) noexcept;
    CodeBuffer& operator=(CodeBuffer&& other) noexcept;
    ~CodeBuffer();

    [[nodiscard]] static std::optional<CodeBuffer> from(std::string_view code) noexcept;
    [[nodiscard]] bool assign(std::string_view code) noexcept;
    void clear() noexcept;
    [[nodiscard]] bool empty() const noexcept { return size_ == 0; }
    [[nodiscard]] std::size_t size() const noexcept { return size_; }
    [[nodiscard]] std::string_view view() const noexcept {
        return std::string_view(bytes_.data(), size_);
    }
    [[nodiscard]] bool all_zero_for_testing() const noexcept;

private:
    std::array<char, 6> bytes_{};
    std::size_t size_ = 0;
};

struct EmailCodeRequest final {
    std::string email;
};

struct EmailCodeAccepted final {
    std::string requestId;
    std::uint64_t expiresAtUnixSeconds = 0;
    std::uint64_t resendAfterUnixSeconds = 0;
};

struct VerifyCodeRequest final {
    std::string requestId;
    CodeBuffer code;

    VerifyCodeRequest(std::string request, CodeBuffer value) noexcept
        : requestId(std::move(request)), code(std::move(value)) {}
    VerifyCodeRequest(const VerifyCodeRequest&) = delete;
    VerifyCodeRequest& operator=(const VerifyCodeRequest&) = delete;
    VerifyCodeRequest(VerifyCodeRequest&&) noexcept = default;
    VerifyCodeRequest& operator=(VerifyCodeRequest&&) noexcept = default;
    ~VerifyCodeRequest();
};

struct AccountSession final {
    std::string sessionToken;
    std::uint64_t expiresAtUnixSeconds = 0;

    AccountSession() = default;
    AccountSession(std::string token, std::uint64_t expiresAt) noexcept
        : sessionToken(std::move(token)), expiresAtUnixSeconds(expiresAt) {}
    AccountSession(const AccountSession&) = delete;
    AccountSession& operator=(const AccountSession&) = delete;
    AccountSession(AccountSession&& other) noexcept;
    AccountSession& operator=(AccountSession&& other) noexcept;
    ~AccountSession();
};

using EmailActivationCompletion = std::function<void(ActivationOperation, std::string)>;

[[nodiscard]] std::optional<EmailCodeRequest> parse_email_code_request(
    std::string_view json
);
[[nodiscard]] std::optional<std::string> serialize_email_code_request(
    const EmailCodeRequest& request
);
[[nodiscard]] std::optional<EmailCodeAccepted> parse_email_code_accepted(
    std::string_view json
);
[[nodiscard]] std::optional<VerifyCodeRequest> parse_verify_code_request(
    std::string_view json
);
[[nodiscard]] std::optional<std::string> serialize_verify_code_request(
    const VerifyCodeRequest& request
);
[[nodiscard]] std::optional<AccountSession> parse_account_session(
    std::string_view json
);

struct EmailActivationEffects final {
    /// The route is selected by the existing account-authenticator transport. This seam carries
    /// only canonical JSON and an operation fence; it deliberately contains no guessed endpoint.
    std::function<bool(ActivationOperation, std::string_view)> sendEmailCodeRequest;
    std::function<bool(ActivationOperation, std::string_view)> sendEmailCodeVerification;
    /// Production composition uses these forms to complete on a worker thread. The client
    /// applies the response through its operation/generation fence; tests may continue to use the
    /// synchronous initiation seams above.
    std::function<bool(
        ActivationOperation, std::string_view, EmailActivationCompletion
    )> sendEmailCodeRequestAsync;
    std::function<bool(
        ActivationOperation, std::string_view, EmailActivationCompletion
    )> sendEmailCodeVerificationAsync;
    /// Approved direct checkout is an external provider effect. Its callback receives no price,
    /// SKU, payment flag, account subject or grant and therefore cannot self-authorize.
    std::function<bool(ActivationOperation)> openApprovedDirectCheckout;
};

struct EmailActivationSnapshot final {
    EmailActivationState state = EmailActivationState::locked;
    ActivationOperation operation;
    std::string requestId;
    std::uint64_t codeExpiresAtUnixSeconds = 0;
    std::uint64_t resendAfterUnixSeconds = 0;
    std::uint64_t sessionExpiresAtUnixSeconds = 0;
    std::uint64_t grantVersion = 0;
    bool sessionPresent = false;
};

/// Windows-owned client state for SC-EMAIL-ACTIVATION-v1. It owns request/generation fencing and
/// transient secret buffers; it never normalizes email, invents an endpoint, or treats a code or
/// direct-checkout callback as a runtime grant.
class EmailActivationClient final {
public:
    explicit EmailActivationClient(EmailActivationEffects effects = {});
    ~EmailActivationClient();

    EmailActivationClient(const EmailActivationClient&) = delete;
    EmailActivationClient& operator=(const EmailActivationClient&) = delete;

    [[nodiscard]] ActivationOperation request_email_code(std::string_view email);
    [[nodiscard]] EmailActivationResponse apply_email_code_response(
        ActivationOperation operation,
        std::string_view json
    );
    [[nodiscard]] ActivationOperation verify_email_code(CodeBuffer code, std::uint64_t now);
    [[nodiscard]] EmailActivationResponse apply_session_response(
        ActivationOperation operation,
        std::string_view json,
        std::uint64_t now
    );

    [[nodiscard]] ActivationOperation open_approved_direct_checkout();
    [[nodiscard]] bool observe_direct_checkout_return(ActivationOperation operation) noexcept;
    [[nodiscard]] bool begin_payment_or_restore() noexcept;
    [[nodiscard]] bool begin_device_enrollment() noexcept;
    [[nodiscard]] bool begin_grant_refresh() noexcept;
    [[nodiscard]] bool accept_verified_grant(
        ActivationOperation operation,
        const CommercialGrantAuthorization& authorization,
        std::uint64_t now
    ) noexcept;
    [[nodiscard]] ActivationOperation begin_account_deletion() noexcept;
    [[nodiscard]] bool fail_account_deletion(ActivationOperation operation) noexcept;
    [[nodiscard]] bool claim_account_deletion_completion(
        ActivationOperation operation
    ) noexcept;
    void finish_account_deletion(ActivationOperation operation) noexcept;

    void cancel() noexcept;
    void revoke() noexcept;
    [[nodiscard]] std::optional<std::string> account_bearer(std::uint64_t now) const;
    [[nodiscard]] EmailActivationSnapshot snapshot() const;
    [[nodiscard]] bool code_buffer_is_clear_for_testing() const noexcept;

private:
    [[nodiscard]] ActivationOperation next_operation_locked() noexcept;
    void reset_locked() noexcept;
    void fail_if_current(ActivationOperation operation) noexcept;

    EmailActivationEffects effects_;
    mutable std::mutex mutex_;
    EmailActivationState state_ = EmailActivationState::locked;
    ActivationOperation current_;
    std::uint64_t nextOperation_ = 0;
    std::uint64_t nextGeneration_ = 0;
    std::string requestId_;
    std::uint64_t codeExpiresAtUnixSeconds_ = 0;
    std::uint64_t resendAfterUnixSeconds_ = 0;
    std::optional<AccountSession> session_;
    CodeBuffer codeBuffer_;
    std::uint64_t grantVersion_ = 0;
    EmailActivationState accountDeletionReturnState_ = EmailActivationState::locked;
    bool accountDeletionCompletionClaimed_ = false;
};

/// Process-local Windows activation owner used by the native view and the injected account
/// transport.
EmailActivationClient& windows_email_activation_client();

}  // namespace superconnect
