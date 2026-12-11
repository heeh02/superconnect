#include "commercial/email_activation.hpp"

#include <algorithm>
#include <chrono>
#include <limits>
#include <utility>

namespace superconnect {
namespace {

void wipe_bytes(char* bytes, std::size_t size) noexcept {
    auto* value = reinterpret_cast<volatile unsigned char*>(bytes);
    while (size-- != 0) *value++ = 0;
}

void wipe_string(std::string& value) noexcept {
    if (!value.empty()) wipe_bytes(value.data(), value.size());
    value.clear();
}

std::uint64_t unix_now_seconds() noexcept {
    const auto now = std::chrono::system_clock::now().time_since_epoch();
    const auto seconds = std::chrono::duration_cast<std::chrono::seconds>(now).count();
    return seconds > 0 ? static_cast<std::uint64_t>(seconds) : 0;
}

}  // namespace

CodeBuffer::CodeBuffer(CodeBuffer&& other) noexcept
    : bytes_(other.bytes_), size_(other.size_) {
    other.clear();
}

CodeBuffer& CodeBuffer::operator=(CodeBuffer&& other) noexcept {
    if (this == &other) return *this;
    clear();
    bytes_ = other.bytes_;
    size_ = other.size_;
    other.clear();
    return *this;
}

CodeBuffer::~CodeBuffer() {
    clear();
}

std::optional<CodeBuffer> CodeBuffer::from(std::string_view code) noexcept {
    CodeBuffer output;
    if (!output.assign(code)) return std::nullopt;
    return output;
}

bool CodeBuffer::assign(std::string_view code) noexcept {
    clear();
    if (code.size() != bytes_.size()
        || !std::all_of(code.begin(), code.end(), [](char value) {
               return value >= '0' && value <= '9';
           })) {
        return false;
    }
    std::copy(code.begin(), code.end(), bytes_.begin());
    size_ = bytes_.size();
    return true;
}

void CodeBuffer::clear() noexcept {
    wipe_bytes(bytes_.data(), bytes_.size());
    size_ = 0;
}

bool CodeBuffer::all_zero_for_testing() const noexcept {
    return size_ == 0
        && std::all_of(bytes_.begin(), bytes_.end(), [](char value) { return value == 0; });
}

VerifyCodeRequest::~VerifyCodeRequest() {
    requestId.clear();
    code.clear();
}

AccountSession::AccountSession(AccountSession&& other) noexcept
    : sessionToken(std::move(other.sessionToken)),
      expiresAtUnixSeconds(other.expiresAtUnixSeconds) {
    wipe_string(other.sessionToken);
    other.expiresAtUnixSeconds = 0;
}

AccountSession& AccountSession::operator=(AccountSession&& other) noexcept {
    if (this == &other) return *this;
    wipe_string(sessionToken);
    sessionToken = std::move(other.sessionToken);
    expiresAtUnixSeconds = other.expiresAtUnixSeconds;
    wipe_string(other.sessionToken);
    other.expiresAtUnixSeconds = 0;
    return *this;
}

AccountSession::~AccountSession() {
    wipe_string(sessionToken);
    expiresAtUnixSeconds = 0;
}

EmailActivationClient::EmailActivationClient(EmailActivationEffects effects)
    : effects_(std::move(effects)) {}

EmailActivationClient::~EmailActivationClient() {
    cancel();
}

ActivationOperation EmailActivationClient::next_operation_locked() noexcept {
    if (nextOperation_ == std::numeric_limits<std::uint64_t>::max()
        || nextGeneration_ == std::numeric_limits<std::uint64_t>::max()) {
        return {};
    }
    return {++nextOperation_, ++nextGeneration_};
}

void EmailActivationClient::reset_locked() noexcept {
    state_ = EmailActivationState::locked;
    current_ = {};
    requestId_.clear();
    codeExpiresAtUnixSeconds_ = 0;
    resendAfterUnixSeconds_ = 0;
    session_.reset();
    codeBuffer_.clear();
    grantVersion_ = 0;
    accountDeletionReturnState_ = EmailActivationState::locked;
    accountDeletionCompletionClaimed_ = false;
}

void EmailActivationClient::fail_if_current(ActivationOperation operation) noexcept {
    std::scoped_lock lock(mutex_);
    if (current_ == operation) reset_locked();
}

ActivationOperation EmailActivationClient::request_email_code(std::string_view email) {
    EmailCodeRequest request{std::string(email)};
    auto payload = serialize_email_code_request(request);
    wipe_string(request.email);
    if (!payload) {
        std::scoped_lock lock(mutex_);
        reset_locked();
        return {};
    }

    ActivationOperation operation;
    {
        std::scoped_lock lock(mutex_);
        reset_locked();
        operation = next_operation_locked();
        if (operation.valid()) {
            current_ = operation;
            state_ = EmailActivationState::requestingEmailCode;
        }
    }
    if (!operation.valid()) {
        wipe_string(*payload);
        return {};
    }

    const bool sent = effects_.sendEmailCodeRequestAsync
        ? effects_.sendEmailCodeRequestAsync(
            operation, *payload,
            [this](ActivationOperation completed, std::string response) {
                static_cast<void>(apply_email_code_response(completed, response));
                wipe_string(response);
            }
        )
        : effects_.sendEmailCodeRequest
            && effects_.sendEmailCodeRequest(operation, *payload);
    wipe_string(*payload);
    if (!sent) {
        fail_if_current(operation);
        return {};
    }
    return operation;
}

EmailActivationResponse EmailActivationClient::apply_email_code_response(
    ActivationOperation operation,
    std::string_view json
) {
    {
        std::scoped_lock lock(mutex_);
        if (current_ != operation || state_ != EmailActivationState::requestingEmailCode) {
            return EmailActivationResponse::stale;
        }
    }
    const auto response = parse_email_code_accepted(json);
    std::scoped_lock lock(mutex_);
    if (current_ != operation || state_ != EmailActivationState::requestingEmailCode) {
        return EmailActivationResponse::stale;
    }
    if (!response) {
        reset_locked();
        return EmailActivationResponse::invalid;
    }
    requestId_ = response->requestId;
    codeExpiresAtUnixSeconds_ = response->expiresAtUnixSeconds;
    resendAfterUnixSeconds_ = response->resendAfterUnixSeconds;
    state_ = EmailActivationState::awaitingEmailCode;
    return EmailActivationResponse::accepted;
}

ActivationOperation EmailActivationClient::verify_email_code(
    CodeBuffer code,
    std::uint64_t now
) {
    std::optional<VerifyCodeRequest> request;
    ActivationOperation operation;
    {
        std::scoped_lock lock(mutex_);
        if (state_ != EmailActivationState::awaitingEmailCode || requestId_.empty()
            || (now != 0 && now >= codeExpiresAtUnixSeconds_)) {
            code.clear();
            if (state_ == EmailActivationState::awaitingEmailCode) reset_locked();
            return {};
        }
        operation = next_operation_locked();
        if (!operation.valid()) {
            code.clear();
            reset_locked();
            return {};
        }
        codeBuffer_ = std::move(code);
        request.emplace(requestId_, std::move(codeBuffer_));
        current_ = operation;
        state_ = EmailActivationState::verifyingEmailCode;
    }
    auto payload = serialize_verify_code_request(*request);
    if (!payload) {
        request.reset();
        fail_if_current(operation);
        return {};
    }
    const bool sent = effects_.sendEmailCodeVerificationAsync
        ? effects_.sendEmailCodeVerificationAsync(
            operation, *payload,
            [this](ActivationOperation completed, std::string response) {
                static_cast<void>(apply_session_response(
                    completed, response, unix_now_seconds()));
                wipe_string(response);
            }
        )
        : effects_.sendEmailCodeVerification
            && effects_.sendEmailCodeVerification(operation, *payload);
    wipe_string(*payload);
    request.reset();
    if (!sent) {
        fail_if_current(operation);
        return {};
    }
    return operation;
}

EmailActivationResponse EmailActivationClient::apply_session_response(
    ActivationOperation operation,
    std::string_view json,
    std::uint64_t now
) {
    {
        std::scoped_lock lock(mutex_);
        if (current_ != operation || state_ != EmailActivationState::verifyingEmailCode) {
            return EmailActivationResponse::stale;
        }
    }
    auto response = parse_account_session(json);
    if (response && now != 0
        && (response->expiresAtUnixSeconds <= now
            || response->expiresAtUnixSeconds - now > 900)) {
        response.reset();
    }
    std::scoped_lock lock(mutex_);
    if (current_ != operation || state_ != EmailActivationState::verifyingEmailCode) {
        return EmailActivationResponse::stale;
    }
    codeBuffer_.clear();
    if (!response) {
        reset_locked();
        return EmailActivationResponse::invalid;
    }
    session_ = std::move(*response);
    state_ = EmailActivationState::accountAuthenticated;
    return EmailActivationResponse::accepted;
}

ActivationOperation EmailActivationClient::open_approved_direct_checkout() {
    ActivationOperation operation;
    std::optional<AccountSession> preservedSession;
    {
        std::scoped_lock lock(mutex_);
        if (state_ == EmailActivationState::accountAuthenticated && session_) {
            preservedSession = std::move(session_);
        }
        reset_locked();
        session_ = std::move(preservedSession);
        operation = next_operation_locked();
        if (!operation.valid()) return {};
        current_ = operation;
        state_ = EmailActivationState::openingDirectCheckout;
    }
    const bool opened = effects_.openApprovedDirectCheckout
        && effects_.openApprovedDirectCheckout(operation);
    if (!opened) {
        fail_if_current(operation);
        return {};
    }
    return operation;
}

bool EmailActivationClient::observe_direct_checkout_return(ActivationOperation operation) noexcept {
    std::scoped_lock lock(mutex_);
    if (current_ != operation || state_ != EmailActivationState::openingDirectCheckout) {
        return false;
    }
    state_ = EmailActivationState::verifyingPaymentOrRestore;
    return true;
}

bool EmailActivationClient::begin_payment_or_restore() noexcept {
    std::scoped_lock lock(mutex_);
    if (state_ != EmailActivationState::accountAuthenticated) return false;
    const auto operation = next_operation_locked();
    if (!operation.valid()) {
        reset_locked();
        return false;
    }
    current_ = operation;
    state_ = EmailActivationState::verifyingPaymentOrRestore;
    return true;
}

bool EmailActivationClient::begin_device_enrollment() noexcept {
    std::scoped_lock lock(mutex_);
    if (state_ != EmailActivationState::verifyingPaymentOrRestore || !session_) return false;
    const auto operation = next_operation_locked();
    if (!operation.valid()) {
        reset_locked();
        return false;
    }
    current_ = operation;
    state_ = EmailActivationState::enrollingDevice;
    return true;
}

bool EmailActivationClient::begin_grant_refresh() noexcept {
    std::scoped_lock lock(mutex_);
    if (state_ != EmailActivationState::enrollingDevice || !session_) return false;
    const auto operation = next_operation_locked();
    if (!operation.valid()) {
        reset_locked();
        return false;
    }
    current_ = operation;
    state_ = EmailActivationState::refreshingGrant;
    return true;
}

bool EmailActivationClient::accept_verified_grant(
    ActivationOperation operation,
    const CommercialGrantAuthorization& authorization,
    std::uint64_t now
) noexcept {
    std::scoped_lock lock(mutex_);
    if (current_ != operation || state_ != EmailActivationState::refreshingGrant || !session_) {
        return false;
    }
    const auto& grant = authorization.verified();
    if (grant.version == 0 || grant.expiresAt == 0
        || (now != 0 && session_->expiresAtUnixSeconds <= now)
        || (now != 0 && grant.graceUntil < now)) {
        return false;
    }
    grantVersion_ = grant.version;
    state_ = EmailActivationState::authorized;
    return true;
}

ActivationOperation EmailActivationClient::begin_account_deletion() noexcept {
    std::scoped_lock lock(mutex_);
    if (!session_
        || (state_ != EmailActivationState::accountAuthenticated
            && state_ != EmailActivationState::authorized)) {
        return {};
    }
    const auto operation = next_operation_locked();
    if (!operation.valid()) return {};
    accountDeletionReturnState_ = state_;
    accountDeletionCompletionClaimed_ = false;
    current_ = operation;
    state_ = EmailActivationState::deletingAccount;
    return operation;
}

bool EmailActivationClient::fail_account_deletion(ActivationOperation operation) noexcept {
    std::scoped_lock lock(mutex_);
    if (current_ != operation || state_ != EmailActivationState::deletingAccount
        || !session_ || accountDeletionCompletionClaimed_) {
        return false;
    }
    state_ = accountDeletionReturnState_;
    accountDeletionReturnState_ = EmailActivationState::locked;
    accountDeletionCompletionClaimed_ = false;
    return true;
}

bool EmailActivationClient::claim_account_deletion_completion(
    ActivationOperation operation
) noexcept {
    std::scoped_lock lock(mutex_);
    if (current_ != operation || state_ != EmailActivationState::deletingAccount
        || !session_ || accountDeletionCompletionClaimed_) {
        return false;
    }
    accountDeletionCompletionClaimed_ = true;
    return true;
}

void EmailActivationClient::finish_account_deletion(ActivationOperation operation) noexcept {
    std::scoped_lock lock(mutex_);
    if (current_ != operation || state_ != EmailActivationState::deletingAccount
        || !accountDeletionCompletionClaimed_) return;
    reset_locked();
}

void EmailActivationClient::cancel() noexcept {
    std::scoped_lock lock(mutex_);
    reset_locked();
}

void EmailActivationClient::revoke() noexcept {
    std::scoped_lock lock(mutex_);
    reset_locked();
}

std::optional<std::string> EmailActivationClient::account_bearer(std::uint64_t now) const {
    std::scoped_lock lock(mutex_);
    if (!session_ || session_->sessionToken.empty()
        || (now != 0 && now >= session_->expiresAtUnixSeconds)) {
        return std::nullopt;
    }
    std::string result = "Bearer ";
    result += session_->sessionToken;
    if (result.size() > kEmailActivationMaxJsonBytes) return std::nullopt;
    return result;
}

EmailActivationSnapshot EmailActivationClient::snapshot() const {
    std::scoped_lock lock(mutex_);
    return {
        .state = state_,
        .operation = current_,
        .requestId = requestId_,
        .codeExpiresAtUnixSeconds = codeExpiresAtUnixSeconds_,
        .resendAfterUnixSeconds = resendAfterUnixSeconds_,
        .sessionExpiresAtUnixSeconds = session_ ? session_->expiresAtUnixSeconds : 0,
        .grantVersion = grantVersion_,
        .sessionPresent = session_.has_value(),
    };
}

bool EmailActivationClient::code_buffer_is_clear_for_testing() const noexcept {
    std::scoped_lock lock(mutex_);
    return codeBuffer_.all_zero_for_testing();
}

}  // namespace superconnect
