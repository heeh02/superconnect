#pragma once

#ifdef _WIN32

#include <windows.h>

#include <cstdint>
#include <span>
#include <vector>

namespace superconnect {

inline void windows_video_wipe_bytes(std::span<std::uint8_t> bytes) noexcept {
    if (!bytes.empty()) SecureZeroMemory(bytes.data(), bytes.size());
}

inline void windows_video_wipe_bytes(std::vector<std::uint8_t>& bytes) noexcept {
    windows_video_wipe_bytes(std::span(bytes));
}

class WindowsVideoScopedByteWipe final {
public:
    explicit WindowsVideoScopedByteWipe(
        std::vector<std::uint8_t>* bytes
    ) noexcept : bytes_(bytes) {}

    ~WindowsVideoScopedByteWipe() {
        if (bytes_) windows_video_wipe_bytes(*bytes_);
    }

    WindowsVideoScopedByteWipe(const WindowsVideoScopedByteWipe&) = delete;
    WindowsVideoScopedByteWipe& operator=(const WindowsVideoScopedByteWipe&) = delete;

private:
    std::vector<std::uint8_t>* bytes_ = nullptr;
};

}  // namespace superconnect

#endif
