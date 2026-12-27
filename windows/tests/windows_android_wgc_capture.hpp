#pragma once

#ifdef _WIN32

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "win/windows_source_capture.hpp"

#include <windows.h>

#include <cstdint>
#include <string>

namespace superconnect::windows_android_lab {

struct RealWgcMonitor final {
    HMONITOR handle = nullptr;
    RECT bounds{};
    std::uint32_t width = 0;
    std::uint32_t height = 0;
    DXGI_MODE_ROTATION rotation = DXGI_MODE_ROTATION_IDENTITY;
    std::wstring deviceName;
};

void require_real_wgc_interactive_session();
int check_owned_window_capture();
RealWgcMonitor select_real_wgc_monitor(std::uint32_t index);

class RealWgcMarkerWindow final {
public:
    // With no monitor this is an opaque, non-activating test window. Its HWND
    // is the sole capture target, never the display behind it.
    static constexpr int testWidth = 640, testHeight = 360;
    static constexpr int hdWidth = 1920, hdHeight = 1080;
    explicit RealWgcMarkerWindow(const RealWgcMonitor* monitor = nullptr, bool fullHd = false);
    HWND handle() const noexcept { return window_; }
    ~RealWgcMarkerWindow();

    RealWgcMarkerWindow(const RealWgcMarkerWindow&) = delete;
    RealWgcMarkerWindow& operator=(const RealWgcMarkerWindow&) = delete;

    void advance_and_flush(std::uint64_t count);

private:
    HWND window_ = nullptr;
    bool windowOnly_ = false;
};

}  // namespace superconnect::windows_android_lab

#endif
