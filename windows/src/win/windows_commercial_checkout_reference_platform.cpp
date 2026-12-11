#include "win/windows_commercial_access.hpp"
#include "win/windows_commercial_storage.hpp"

#include <cstddef>
#include <filesystem>
#include <optional>
#include <string>
#include <string_view>

namespace superconnect {

#ifdef _WIN32
namespace {

constexpr std::size_t kMaximumReferenceBytes = 64;
constexpr std::size_t kMaximumProtectedReferenceBytes = 4'096;
constexpr char kReferenceEntropy[] = "Superconnect:SC-CHECKOUT-REFERENCE-v1";

std::optional<std::filesystem::path> reference_path() {
    const auto root = windows_commercial_local_app_data();
    if (!root) return std::nullopt;
    return *root / L"Superconnect" / L"Commercial" / L"checkout-reference.bin";
}

bool valid_reference(std::string_view value) noexcept {
    if (value.size() <= 4 || value.size() > kMaximumReferenceBytes
        || value.substr(0, 4) != "txn_") return false;
    for (const unsigned char byte : value) {
        const bool valid = (byte >= 'a' && byte <= 'z') || (byte >= 'A' && byte <= 'Z')
            || (byte >= '0' && byte <= '9') || byte == '_' || byte == '-';
        if (!valid) return false;
    }
    return true;
}

}  // namespace
#endif

bool windows_store_checkout_reference(std::string_view transactionId) {
#ifdef _WIN32
    if (!valid_reference(transactionId)) return false;
    const auto path = reference_path();
    if (!path) return false;
    const auto clear = std::span<const std::uint8_t>(
        reinterpret_cast<const std::uint8_t*>(transactionId.data()), transactionId.size());
    auto protectedBytes = windows_commercial_protect(
        clear, kReferenceEntropy, kMaximumReferenceBytes);
    if (!protectedBytes) return false;
    const bool written = windows_commercial_write_file_atomically(*path, *protectedBytes);
    windows_commercial_wipe(*protectedBytes);
    return written;
#else
    static_cast<void>(transactionId);
    return false;
#endif
}

std::optional<std::string> windows_load_checkout_reference() {
#ifdef _WIN32
    const auto path = reference_path();
    if (!path) return std::nullopt;
    auto protectedBytes = windows_commercial_read_file(
        *path, kMaximumProtectedReferenceBytes);
    if (!protectedBytes) return std::nullopt;
    auto clear = windows_commercial_unprotect(
        *protectedBytes, kReferenceEntropy, kMaximumReferenceBytes);
    windows_commercial_wipe(*protectedBytes);
    if (!clear) return std::nullopt;
    std::string reference(
        reinterpret_cast<const char*>(clear->data()), clear->size());
    windows_commercial_wipe(*clear);
    if (!valid_reference(reference)) {
        static_cast<void>(windows_clear_checkout_reference());
        return std::nullopt;
    }
    return reference;
#else
    return std::nullopt;
#endif
}

bool windows_clear_checkout_reference() noexcept {
#ifdef _WIN32
    if (const auto path = reference_path()) {
        std::error_code error;
        static_cast<void>(std::filesystem::remove(*path, error));
        if (error) return false;
        return !std::filesystem::exists(*path, error) && !error;
    }
#endif
    return false;
}

}  // namespace superconnect
