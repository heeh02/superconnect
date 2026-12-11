#include "win/windows_commercial_access.hpp"

#include "commercial/commercial_grant.hpp"

#include <algorithm>
#include <array>
#include <cstdint>
#include <mutex>
#include <utility>

namespace superconnect {
namespace {

bool all_zero(const std::array<std::uint8_t, 32>& value) noexcept {
    return std::all_of(value.begin(), value.end(), [](std::uint8_t byte) { return byte == 0; });
}

}  // namespace

bool WindowsCommercialAccessConfig::configured() const noexcept {
    return publicKeySec1.size() == 65
        && !issuer.empty()
        && !audience.empty()
        && !all_zero(deviceThumbprint);
}

WindowsCommercialAccess::WindowsCommercialAccess(
    WindowsCommercialAccessConfig config,
    WindowsCommercialAccessStorage storage
) : config_(std::move(config)), storage_(std::move(storage)) {
    if (all_zero(config_.deviceThumbprint) && storage_.deviceThumbprint) {
        if (const auto thumbprint = storage_.deviceThumbprint()) {
            config_.deviceThumbprint = *thumbprint;
        }
    }
    load_account_deletion_fence_locked();
}

void WindowsCommercialAccess::configure(WindowsCommercialAccessConfig config) {
    std::scoped_lock lock(mutex_);
    authorization_.reset();
    listenerFence_ = {};
    config_ = std::move(config);
    if (all_zero(config_.deviceThumbprint) && storage_.deviceThumbprint) {
        if (const auto thumbprint = storage_.deviceThumbprint()) {
            config_.deviceThumbprint = *thumbprint;
        }
    }
    state_ = WindowsCommercialAccessState::locked;
    load_account_deletion_fence_locked();
}

void WindowsCommercialAccess::lock_without_clearing_cache() noexcept {
    authorization_.reset();
    listenerFence_ = {};
    state_ = WindowsCommercialAccessState::locked;
}

void WindowsCommercialAccess::load_account_deletion_fence_locked() noexcept {
    accountDeletionFence_ = storage_.loadAccountDeletionFence
        ? storage_.loadAccountDeletionFence()
        : WindowsAccountDeletionFenceState::absent;
    if (accountDeletionFence_ != WindowsAccountDeletionFenceState::absent) {
        lock_without_clearing_cache();
        state_ = WindowsCommercialAccessState::revoked;
    }
}

bool WindowsCommercialAccess::restore_cached_grant(
    WindowsListenerFence fence,
    std::uint64_t wallClock,
    std::uint64_t trustedServerTime
) {
    std::scoped_lock lock(mutex_);
    lock_without_clearing_cache();
    load_account_deletion_fence_locked();
    if (accountDeletionFence_ != WindowsAccountDeletionFenceState::absent) return false;
    if (!fence.valid() || !config_.configured() || !storage_.loadGrant) return false;
    auto token = storage_.loadGrant();
    if (!token || token->empty()) return false;
    const auto verified = verify_commercial_grant(
        *token,
        config_.publicKeySec1,
        config_.issuer,
        config_.audience,
        config_.deviceThumbprint,
        wallClock,
        trustedServerTime
    );
    if (!token->empty()) {
        auto* bytes = reinterpret_cast<volatile std::uint8_t*>(token->data());
        for (std::size_t index = 0; index < token->size(); ++index) bytes[index] = 0;
    }
    if (!verified) {
        if (storage_.clearGrant) static_cast<void>(storage_.clearGrant());
        return false;
    }
    authorization_.emplace(CommercialGrantAuthorization(*verified));
    listenerFence_ = fence;
    state_ = WindowsCommercialAccessState::authorized;
    return true;
}

bool WindowsCommercialAccess::verify_and_cache(
    WindowsListenerFence fence,
    std::span<const std::uint8_t> token,
    std::uint64_t wallClock,
    std::uint64_t trustedServerTime
) {
    if (!fence.valid() || !config_.configured() || !storage_.storeGrant
        || !storage_.deviceProofCompleted || !storage_.deviceProofCompleted(fence)) {
        return false;
    }
    const auto verified = verify_commercial_grant(
        token,
        config_.publicKeySec1,
        config_.issuer,
        config_.audience,
        config_.deviceThumbprint,
        wallClock,
        trustedServerTime
    );
    if (!verified || !storage_.storeGrant(token)) return false;
    if (accountDeletionFence_ != WindowsAccountDeletionFenceState::absent) {
        if (!storage_.clearAccountDeletionFence
            || !storage_.clearAccountDeletionFence()) {
            return false;
        }
        accountDeletionFence_ = WindowsAccountDeletionFenceState::absent;
    }
    authorization_.emplace(CommercialGrantAuthorization(*verified));
    listenerFence_ = fence;
    state_ = WindowsCommercialAccessState::authorized;
    return true;
}

bool WindowsCommercialAccess::accept_signed_grant(
    WindowsListenerFence fence,
    std::span<const std::uint8_t> token,
    std::uint64_t wallClock,
    std::uint64_t trustedServerTime
) {
    std::scoped_lock lock(mutex_);
    // A failed refresh never turns a previous grant into a new grant, but it does fence the
    // listener closed until a fresh provider-signed grant is accepted.
    lock_without_clearing_cache();
    return verify_and_cache(fence, token, wallClock, trustedServerTime);
}

WindowsCommercialAccountDeletionCleanup
WindowsCommercialAccess::begin_account_deletion_cleanup() noexcept {
    std::scoped_lock lock(mutex_);
    accountDeletionFence_ = WindowsAccountDeletionFenceState::pendingCleanup;
    WindowsCommercialAccountDeletionCleanup result;
    result.fencePersisted = storage_.storeAccountDeletionFence
        && storage_.storeAccountDeletionFence(
            WindowsAccountDeletionFenceState::pendingCleanup);
    lock_without_clearing_cache();
    state_ = WindowsCommercialAccessState::revoked;
    if (!result.fencePersisted) return result;
    result.grantCacheCleared = storage_.clearGrant && storage_.clearGrant();
    return result;
}

bool WindowsCommercialAccess::finish_account_deletion_cleanup(
    const WindowsCommercialAccountDeletionCleanup& cleanup,
    bool checkoutReferenceCleared
) noexcept {
    std::scoped_lock lock(mutex_);
    if (accountDeletionFence_ == WindowsAccountDeletionFenceState::absent
        || !cleanup.fencePersisted || !cleanup.grantCacheCleared
        || !checkoutReferenceCleared || !storage_.storeAccountDeletionFence
        || !storage_.storeAccountDeletionFence(
            WindowsAccountDeletionFenceState::complete)) {
        return false;
    }
    accountDeletionFence_ = WindowsAccountDeletionFenceState::complete;
    return true;
}

void WindowsCommercialAccess::lock() noexcept {
    std::scoped_lock lock(mutex_);
    lock_without_clearing_cache();
}

void WindowsCommercialAccess::clear_or_revoke() noexcept {
    std::scoped_lock lock(mutex_);
    if (storage_.clearGrant) static_cast<void>(storage_.clearGrant());
    authorization_.reset();
    listenerFence_ = {};
    state_ = WindowsCommercialAccessState::revoked;
}

bool WindowsCommercialAccess::authorized() const noexcept {
    std::scoped_lock lock(mutex_);
    return state_ == WindowsCommercialAccessState::authorized && authorization_.has_value();
}

WindowsCommercialAccessState WindowsCommercialAccess::state() const noexcept {
    std::scoped_lock lock(mutex_);
    return state_;
}

bool WindowsCommercialAccess::listener_allowed(
    WindowsListenerFence fence,
    std::uint64_t wallClock,
    std::uint64_t trustedServerTime
) noexcept {
    std::scoped_lock lock(mutex_);
    if (state_ != WindowsCommercialAccessState::authorized
        || !authorization_ || fence != listenerFence_) {
        return false;
    }
    const auto effectiveNow = std::max(wallClock, trustedServerTime);
    if (effectiveNow != 0 && effectiveNow > authorization_->verified().graceUntil) {
        if (storage_.clearGrant) static_cast<void>(storage_.clearGrant());
        lock_without_clearing_cache();
        return false;
    }
    return true;
}

std::optional<CommercialGrantAuthorization> WindowsCommercialAccess::authorization() const {
    std::scoped_lock lock(mutex_);
    if (!authorization_) return std::nullopt;
    return *authorization_;
}

std::optional<WindowsListenerFence> WindowsCommercialAccess::listener_fence() const {
    std::scoped_lock lock(mutex_);
    if (!authorization_ || state_ != WindowsCommercialAccessState::authorized
        || !listenerFence_.valid()) return std::nullopt;
    return listenerFence_;
}

WindowsCommercialAccessSnapshot WindowsCommercialAccess::snapshot() const {
    std::scoped_lock lock(mutex_);
    return {
        .state = state_,
        .listenerFence = listenerFence_,
        .authorized = state_ == WindowsCommercialAccessState::authorized
            && authorization_.has_value(),
        .fenceBound = listenerFence_.valid(),
        .accountDeletionFenced =
            accountDeletionFence_ != WindowsAccountDeletionFenceState::absent,
        .accountDeletionCleanupPartial =
            accountDeletionFence_ == WindowsAccountDeletionFenceState::pendingCleanup,
    };
}

WindowsCommercialAccess& windows_commercial_access() {
    static WindowsCommercialAccess access(
        WindowsCommercialAccessConfig{}, make_windows_commercial_access_storage());
    return access;
}

bool windows_commercial_access_authorized() {
    return windows_commercial_access().authorized();
}

void windows_commercial_access_revoke() noexcept {
    windows_commercial_access().clear_or_revoke();
}

}  // namespace superconnect
