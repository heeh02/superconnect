#pragma once

#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <optional>
#include <span>
#include <string_view>
#include <vector>

namespace superconnect {

using WindowsProtectedBytes = std::vector<std::uint8_t>;

void windows_commercial_wipe(std::span<std::uint8_t> bytes) noexcept;
[[nodiscard]] std::optional<std::filesystem::path> windows_commercial_local_app_data();
[[nodiscard]] std::optional<WindowsProtectedBytes> windows_commercial_protect(
    std::span<const std::uint8_t> clear,
    std::string_view entropy,
    std::size_t maximumBytes
);
[[nodiscard]] std::optional<WindowsProtectedBytes> windows_commercial_unprotect(
    std::span<const std::uint8_t> protectedBytes,
    std::string_view entropy,
    std::size_t maximumBytes
);
[[nodiscard]] std::optional<WindowsProtectedBytes> windows_commercial_read_file(
    const std::filesystem::path& path,
    std::size_t maximumBytes
);
[[nodiscard]] bool windows_commercial_write_file_atomically(
    const std::filesystem::path& path,
    std::span<const std::uint8_t> bytes
);

}  // namespace superconnect
