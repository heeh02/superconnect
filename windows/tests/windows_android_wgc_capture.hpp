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
RealWgcMonitor select_real_wgc_monitor(std::uint32_t index);

class RealWgcMarkerWindow final {
public:
    explicit RealWgcMarkerWindow(const RealWgcMonitor& monitor);
    ~RealWgcMarkerWindow();

    RealWgcMarkerWindow(const RealWgcMarkerWindow&) = delete;
    RealWgcMarkerWindow& operator=(const RealWgcMarkerWindow&) = delete;

    void advance_and_flush(std::uint64_t count);

private:
    HWND window_ = nullptr;
};

}  // namespace superconnect::windows_android_lab

#endif
