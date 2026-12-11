#include "win/windows_commercial_access.hpp"
#include "win/windows_commercial_fence.hpp"
#include "win/windows_commercial_storage.hpp"

#include <algorithm>
#include <cstdint>
#include <filesystem>
#include <optional>
#include <string_view>

#ifdef _WIN32
#include <windows.h>
#endif

namespace superconnect {

#ifdef _WIN32
namespace {

constexpr std::size_t kMaximumGrantBytes = 4'096;
constexpr char kGrantEntropy[] = "Superconnect:SC-LICENSE-v1:Windows-user-cache";
constexpr std::string_view kPendingDeletionFence =
    "SC-ACCOUNT-DELETED-v1:PENDING";
constexpr std::string_view kCompleteDeletionFence =
    "SC-ACCOUNT-DELETED-v1:COMPLETE";

std::optional<std::filesystem::path> grant_cache_path() {
    const auto root = windows_commercial_local_app_data();
    if (!root) return std::nullopt;
    return *root / L"Superconnect" / L"Commercial" / L"grant.bin";
}

std::optional<std::filesystem::path> account_deletion_fence_path() {
    const auto root = windows_commercial_local_app_data();
    if (!root) return std::nullopt;
    return *root / L"Superconnect" / L"Commercial" / L"account-deletion.fence";
}

bool remove_file_if_present(const std::filesystem::path& path) noexcept {
    std::error_code error;
    static_cast<void>(std::filesystem::remove(path, error));
    if (error) return false;
    return !std::filesystem::exists(path, error) && !error;
}

std::uint64_t unix_now() noexcept {
    FILETIME fileTime{};
    GetSystemTimeAsFileTime(&fileTime);
    ULARGE_INTEGER ticks{};
    ticks.LowPart = fileTime.dwLowDateTime;
    ticks.HighPart = fileTime.dwHighDateTime;
    constexpr std::uint64_t kWindowsToUnixSeconds = 11'644'473'600ULL;
    const auto seconds = ticks.QuadPart / 10'000'000ULL;
    return seconds > kWindowsToUnixSeconds ? seconds - kWindowsToUnixSeconds : 0;
}

}  // namespace
#endif

WindowsCommercialAccessStorage make_windows_commercial_access_storage() {
    WindowsCommercialAccessStorage storage;
#ifdef _WIN32
    storage.loadGrant = []() -> std::optional<WindowsCommercialCacheBytes> {
        const auto path = grant_cache_path();
        if (!path) return std::nullopt;
        auto protectedBytes = windows_commercial_read_file(*path, kMaximumGrantBytes * 2U);
        if (!protectedBytes) return std::nullopt;
        auto clear = windows_commercial_unprotect(*protectedBytes, kGrantEntropy,
                                                   kMaximumGrantBytes);
        windows_commercial_wipe(*protectedBytes);
        return clear;
    };
    storage.storeGrant = [](std::span<const std::uint8_t> token) {
        const auto path = grant_cache_path();
        if (!path) return false;
        auto protectedBytes = windows_commercial_protect(token, kGrantEntropy,
                                                         kMaximumGrantBytes);
        if (!protectedBytes) return false;
        const bool written = windows_commercial_write_file_atomically(*path, *protectedBytes);
        windows_commercial_wipe(*protectedBytes);
        return written;
    };
    storage.clearGrant = [] {
        const auto path = grant_cache_path();
        return path && remove_file_if_present(*path);
    };
    storage.loadAccountDeletionFence = [] {
        const auto path = account_deletion_fence_path();
        if (!path) return WindowsAccountDeletionFenceState::pendingCleanup;
        std::error_code error;
        const bool exists = std::filesystem::exists(*path, error);
        if (error) return WindowsAccountDeletionFenceState::pendingCleanup;
        if (!exists) return WindowsAccountDeletionFenceState::absent;
        auto bytes = windows_commercial_read_file(*path, 64);
        if (!bytes) return WindowsAccountDeletionFenceState::pendingCleanup;
        const auto matches = [&bytes](std::string_view marker) {
            return bytes->size() == marker.size()
                && std::equal(bytes->begin(), bytes->end(), marker.begin());
        };
        const auto state = matches(kCompleteDeletionFence)
            ? WindowsAccountDeletionFenceState::complete
            : WindowsAccountDeletionFenceState::pendingCleanup;
        windows_commercial_wipe(*bytes);
        return state;
    };
    storage.storeAccountDeletionFence = [](WindowsAccountDeletionFenceState state) {
        const auto marker = state == WindowsAccountDeletionFenceState::pendingCleanup
            ? kPendingDeletionFence
            : state == WindowsAccountDeletionFenceState::complete
                ? kCompleteDeletionFence : std::string_view{};
        const auto path = account_deletion_fence_path();
        if (!path || marker.empty()) return false;
        const auto bytes = std::span<const std::uint8_t>(
            reinterpret_cast<const std::uint8_t*>(marker.data()), marker.size());
        return windows_commercial_write_file_atomically(*path, bytes);
    };
    storage.clearAccountDeletionFence = [] {
        const auto path = account_deletion_fence_path();
        return path && remove_file_if_present(*path);
    };
    storage.deviceThumbprint = [] {
        return windows_platform_device_key_thumbprint();
    };
    storage.deviceProofCompleted = [](WindowsListenerFence fence) {
        return windows_platform_device_proof_completed(fence);
    };
#endif
    return storage;
}

bool windows_commercial_access_restore() {
#ifdef _WIN32
    const auto fence = windows_commercial_fence_owner().issue();
    if (!fence) return false;
    return windows_commercial_access().restore_cached_grant(*fence, unix_now(), 0);
#else
    return false;
#endif
}

std::optional<WindowsListenerFence> windows_commercial_access_accept_signed_grant(
    std::span<const std::uint8_t> token,
    std::uint64_t wallClock,
    std::uint64_t trustedServerTime
) {
#ifdef _WIN32
    const auto fence = windows_commercial_fence_owner().issue();
    if (!fence || !windows_commercial_access().accept_signed_grant(
            *fence, token, wallClock, trustedServerTime)) {
        return std::nullopt;
    }
    return fence;
#else
    static_cast<void>(token);
    static_cast<void>(wallClock);
    static_cast<void>(trustedServerTime);
    return std::nullopt;
#endif
}

std::optional<WindowsListenerFence> windows_commercial_access_listener_fence() {
    return windows_commercial_access().listener_fence();
}

bool windows_commercial_access_listener_allowed(WindowsListenerFence fence) {
#ifdef _WIN32
    return windows_commercial_access().listener_allowed(fence, unix_now(), 0);
#else
    static_cast<void>(fence);
    return false;
#endif
}

}  // namespace superconnect
