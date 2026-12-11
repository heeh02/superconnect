#pragma once

#include "commercial/commercial_grant.hpp"
#include "commercial/windows_license_service_wire.hpp"

#include <array>
#include <cstdint>
#include <functional>
#include <mutex>
#include <optional>
#include <span>
#include <string>
#include <vector>

#ifdef _WIN32
#include <windows.h>
#endif

namespace superconnect {

using WindowsCommercialCacheBytes = std::vector<std::uint8_t>;

enum class WindowsAccountDeletionFenceState : std::uint8_t {
    absent,
    pendingCleanup,
    complete,
};

struct WindowsListenerFence final {
    std::uint64_t operation = 0;
    std::uint64_t generation = 0;

    [[nodiscard]] bool valid() const noexcept {
        return operation != 0 && generation != 0;
    }
    friend bool operator==(const WindowsListenerFence&, const WindowsListenerFence&) = default;
};

struct WindowsCommercialAccessStorage final {
    /// The cache callbacks are the only persistence seam. The default Windows implementation
    /// protects bytes with current-user DPAPI; tests inject an in-memory/failure/tamper seam.
    std::function<std::optional<WindowsCommercialCacheBytes>()> loadGrant;
    std::function<bool(std::span<const std::uint8_t>)> storeGrant;
    std::function<bool()> clearGrant;
    /// Separate durable marker written before local cache cleanup. A pending marker survives
    /// partial cleanup; both pending and complete markers deny cached-grant restore.
    std::function<WindowsAccountDeletionFenceState()> loadAccountDeletionFence;
    std::function<bool(WindowsAccountDeletionFenceState)> storeAccountDeletionFence;
    std::function<bool()> clearAccountDeletionFence;
    /// This is supplied by the platform-owned P-256 device-key provider, never by a registry ID.
    std::function<std::optional<std::array<std::uint8_t, 32>>()> deviceThumbprint;
    /// Existing SC-DEVICE-PROOF exchange completion. A local checkout/email callback cannot supply
    /// this effect; an absent callback fails closed.
    std::function<bool(WindowsListenerFence)> deviceProofCompleted;
};

struct WindowsCommercialAccessConfig final {
    std::vector<std::uint8_t> publicKeySec1;
    std::string issuer;
    std::string audience;
    std::array<std::uint8_t, 32> deviceThumbprint{};

    [[nodiscard]] bool configured() const noexcept;
};

enum class WindowsCommercialAccessState : std::uint8_t {
    locked,
    authorized,
    revoked,
    unavailable,
};

struct WindowsCommercialAccessSnapshot final {
    WindowsCommercialAccessState state = WindowsCommercialAccessState::locked;
    WindowsListenerFence listenerFence;
    bool authorized = false;
    bool fenceBound = false;
    bool accountDeletionFenced = false;
    bool accountDeletionCleanupPartial = false;
};

struct WindowsCommercialAccountDeletionCleanup final {
    bool fencePersisted = false;
    bool grantCacheCleared = false;
};

/// Verifies and caches only a signed SC-LICENSE-v1 grant. It owns no checkout, email or registry
/// authority. Listener permission is fenced by the same operation/generation that accepted the
/// verified device-bound grant, and revocation invalidates that fence before clearing the cache.
class WindowsCommercialAccess final {
public:
    WindowsCommercialAccess(
        WindowsCommercialAccessConfig config,
        WindowsCommercialAccessStorage storage
    );

    WindowsCommercialAccess(const WindowsCommercialAccess&) = delete;
    WindowsCommercialAccess& operator=(const WindowsCommercialAccess&) = delete;

    void configure(WindowsCommercialAccessConfig config);
    [[nodiscard]] bool restore_cached_grant(
        WindowsListenerFence fence,
        std::uint64_t wallClock,
        std::uint64_t trustedServerTime
    );
    [[nodiscard]] bool accept_signed_grant(
        WindowsListenerFence fence,
        std::span<const std::uint8_t> token,
        std::uint64_t wallClock,
        std::uint64_t trustedServerTime
    );
    [[nodiscard]] WindowsCommercialAccountDeletionCleanup begin_account_deletion_cleanup()
        noexcept;
    [[nodiscard]] bool finish_account_deletion_cleanup(
        const WindowsCommercialAccountDeletionCleanup& cleanup,
        bool checkoutReferenceCleared
    ) noexcept;
    void lock() noexcept;
    void clear_or_revoke() noexcept;

    [[nodiscard]] bool authorized() const noexcept;
    [[nodiscard]] WindowsCommercialAccessState state() const noexcept;
    [[nodiscard]] bool listener_allowed(
        WindowsListenerFence fence,
        std::uint64_t wallClock,
        std::uint64_t trustedServerTime
    ) noexcept;
    [[nodiscard]] std::optional<CommercialGrantAuthorization> authorization() const;
    [[nodiscard]] std::optional<WindowsListenerFence> listener_fence() const;
    [[nodiscard]] WindowsCommercialAccessSnapshot snapshot() const;

private:
    [[nodiscard]] bool verify_and_cache(
        WindowsListenerFence fence,
        std::span<const std::uint8_t> token,
        std::uint64_t wallClock,
        std::uint64_t trustedServerTime
    );
    void lock_without_clearing_cache() noexcept;
    void load_account_deletion_fence_locked() noexcept;

    WindowsCommercialAccessConfig config_;
    WindowsCommercialAccessStorage storage_;
    std::optional<CommercialGrantAuthorization> authorization_;
    WindowsListenerFence listenerFence_;
    WindowsCommercialAccessState state_ = WindowsCommercialAccessState::locked;
    WindowsAccountDeletionFenceState accountDeletionFence_ =
        WindowsAccountDeletionFenceState::absent;
    mutable std::mutex mutex_;
};

/// The production seam uses a user-bound DPAPI grant cache and a DPAPI-protected CNG P-256 device
/// key. Non-Windows hosts return empty effects so portable tests cannot claim native evidence.
[[nodiscard]] WindowsCommercialAccessStorage make_windows_commercial_access_storage();
[[nodiscard]] std::optional<std::array<std::uint8_t, 32>>
windows_platform_device_key_thumbprint();
[[nodiscard]] std::optional<WindowsCommercialDeviceProof>
windows_platform_sign_device_proof(const WindowsCommercialDeviceChallenge& challenge);
void windows_platform_mark_device_proof_completed(WindowsListenerFence fence) noexcept;
[[nodiscard]] bool windows_platform_device_proof_completed(WindowsListenerFence fence) noexcept;
[[nodiscard]] bool windows_store_checkout_reference(std::string_view transactionId);
[[nodiscard]] std::optional<std::string> windows_load_checkout_reference();
[[nodiscard]] bool windows_clear_checkout_reference() noexcept;

WindowsCommercialAccess& windows_commercial_access();
bool windows_commercial_access_authorized();
bool windows_commercial_access_restore();
[[nodiscard]] std::optional<WindowsListenerFence>
windows_commercial_access_accept_signed_grant(
    std::span<const std::uint8_t> token,
    std::uint64_t wallClock,
    std::uint64_t trustedServerTime
);
[[nodiscard]] std::optional<WindowsListenerFence>
windows_commercial_access_listener_fence();
bool windows_commercial_access_listener_allowed(WindowsListenerFence fence);
void windows_commercial_access_revoke() noexcept;

}  // namespace superconnect
