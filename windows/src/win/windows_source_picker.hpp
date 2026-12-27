#pragma once

#ifdef _WIN32
#include <windows.h>

#include <atomic>
#include <cstdint>
#include <memory>
#include <string>

namespace winrt::Windows::Graphics::Capture { struct GraphicsCaptureItem; }

namespace superconnect {

// Preserve the original size for change detection. Only the view-only encoder
// copy may omit a final odd column or row to obtain complete NV12 chroma blocks.
struct WindowsPickedSize final {
    int width = 0;
    int height = 0;
    [[nodiscard]] constexpr bool valid() const noexcept {
        return width >= 2 && height >= 2 && width <= 16384 && height <= 16384;
    }
    [[nodiscard]] constexpr std::uint32_t encoded_width() const noexcept {
        return valid() ? static_cast<std::uint32_t>(width & ~1) : 0;
    }
    [[nodiscard]] constexpr std::uint32_t encoded_height() const noexcept {
        return valid() ? static_cast<std::uint32_t>(height & ~1) : 0;
    }
    bool operator==(const WindowsPickedSize&) const = default;
};

enum class WindowsPickState { pending, selected, cancelled, unavailable, unsupported, closed, retired };

// The event thread can close a target before the completion thread publishes
// it. Neither a late completion nor a stale Closed delegate may revive it.
class WindowsPickTicket final {
public:
    [[nodiscard]] WindowsPickState state() const noexcept { return state_.load(); }
    bool finish(WindowsPickState result) noexcept {
        auto expected = WindowsPickState::pending;
        return state_.compare_exchange_strong(expected, result);
    }
    bool close() noexcept {
        auto current = state();
        while (current == WindowsPickState::pending || current == WindowsPickState::selected) {
            if (state_.compare_exchange_weak(current, WindowsPickState::closed)) return true;
        }
        return false;
    }
    WindowsPickState retire() noexcept { return state_.exchange(WindowsPickState::retired); }
private:
    std::atomic<WindowsPickState> state_{WindowsPickState::pending};
};

/// One invocation of the system capture picker. The only native capture
/// authority here is the exact item returned by that invocation.
class WindowsSourcePicker final {
public:
    [[nodiscard]] static std::shared_ptr<WindowsSourcePicker> begin(HWND owner, WPARAM wake) noexcept;
    ~WindowsSourcePicker();
    WindowsSourcePicker(const WindowsSourcePicker&) = delete;
    WindowsSourcePicker& operator=(const WindowsSourcePicker&) = delete;
    void retire() noexcept;
    [[nodiscard]] WindowsPickState state() const noexcept;
    [[nodiscard]] WindowsPickedSize size() const noexcept;
    [[nodiscard]] bool available() const noexcept;
    [[nodiscard]] std::wstring label() const;
    [[nodiscard]] winrt::Windows::Graphics::Capture::GraphicsCaptureItem item() const noexcept;
private:
    struct Impl;
    WindowsSourcePicker();
    std::shared_ptr<Impl> impl_;
};

} // namespace superconnect
#endif
