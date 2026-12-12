#include "windows_android_wgc_capture.hpp"

#ifdef _WIN32

#include <dwmapi.h>

#include <algorithm>
#include <condition_variable>
#include <limits>
#include <mutex>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

namespace superconnect::windows_android_lab {
namespace {

constexpr std::uint64_t kFrameCount = 10;

void require(bool condition, const char* message) {
    if (!condition) throw std::runtime_error(message);
}

DXGI_MODE_ROTATION rotation_for(DWORD orientation) noexcept {
    switch (orientation) {
    case DMDO_90: return DXGI_MODE_ROTATION_ROTATE90;
    case DMDO_180: return DXGI_MODE_ROTATION_ROTATE180;
    case DMDO_270: return DXGI_MODE_ROTATION_ROTATE270;
    default: return DXGI_MODE_ROTATION_IDENTITY;
    }
}

BOOL CALLBACK collect_monitor(HMONITOR handle, HDC, LPRECT, LPARAM context) {
    auto& monitors = *reinterpret_cast<std::vector<RealWgcMonitor>*>(context);
    MONITORINFOEXW info{};
    info.cbSize = sizeof(info);
    if (!GetMonitorInfoW(handle, &info)) return TRUE;

    DEVMODEW mode{};
    mode.dmSize = sizeof(mode);
    if (!EnumDisplaySettingsW(info.szDevice, ENUM_CURRENT_SETTINGS, &mode)) return TRUE;
    if (mode.dmPelsWidth < 2 || mode.dmPelsHeight < 2
        || (mode.dmPelsWidth & 1U) != 0 || (mode.dmPelsHeight & 1U) != 0) {
        return TRUE;
    }
    monitors.push_back({
        handle,
        info.rcMonitor,
        mode.dmPelsWidth,
        mode.dmPelsHeight,
        rotation_for(mode.dmDisplayOrientation),
        info.szDevice,
    });
    return TRUE;
}

}  // namespace

void require_real_wgc_interactive_session() {
    DWORD sessionId = 0;
    require(ProcessIdToSessionId(GetCurrentProcessId(), &sessionId) != FALSE,
            "real WGC process session lookup failed");
    require(sessionId != 0,
            "real WGC requires an interactive Windows session; SSH Session 0 is rejected");
    const auto desktop = OpenInputDesktop(0, FALSE, DESKTOP_READOBJECTS);
    require(desktop != nullptr, "real WGC requires an unlocked interactive input desktop");
    CloseDesktop(desktop);
}

RealWgcMonitor select_real_wgc_monitor(std::uint32_t index) {
    std::vector<RealWgcMonitor> monitors;
    require(EnumDisplayMonitors(
                nullptr, nullptr, collect_monitor,
                reinterpret_cast<LPARAM>(&monitors)) != FALSE,
            "real WGC monitor enumeration failed");
    require(index < monitors.size(), "real WGC monitor index is unavailable");
    return monitors[index];
}

RealWgcMarkerWindow::RealWgcMarkerWindow(const RealWgcMonitor& monitor) {
    const int monitorWidth = monitor.bounds.right - monitor.bounds.left;
    const int monitorHeight = monitor.bounds.bottom - monitor.bounds.top;
    const int width = std::min(344, monitorWidth);
    const int height = std::min(64, monitorHeight);
    const int left = monitor.bounds.right - width - std::min(20, monitorWidth - width);
    const int top = monitor.bounds.top + std::min(80, monitorHeight - height);
    window_ = CreateWindowExW(
        WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
        L"STATIC",
        L"SUPERCONNECT REAL WGC LAB - READY",
        WS_POPUP | WS_BORDER | WS_VISIBLE | SS_CENTER | SS_CENTERIMAGE,
        left, top, width, height,
        nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
    require(window_ != nullptr, "real WGC marker window creation failed");
    require(SetWindowPos(
                window_, HWND_TOPMOST, left, top, width, height,
                SWP_SHOWWINDOW | SWP_NOACTIVATE) != FALSE,
            "real WGC marker window placement failed");
    require(RedrawWindow(
                window_, nullptr, nullptr,
                RDW_ERASE | RDW_INVALIDATE | RDW_UPDATENOW) != FALSE,
            "real WGC marker initial paint failed");
    require(SUCCEEDED(DwmFlush()), "real WGC marker initial compositor flush failed");
}

RealWgcMarkerWindow::~RealWgcMarkerWindow() {
    if (window_ != nullptr) DestroyWindow(window_);
}

void RealWgcMarkerWindow::advance_and_flush(std::uint64_t count) {
    MSG message{};
    while (PeekMessageW(&message, window_, 0, 0, PM_REMOVE)) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
    require(IsWindow(window_) != FALSE, "test marker closed");
    const auto label = std::wstring(L"SC Desktop Lab  /  ")
        + std::to_wstring(count);
    require(SetWindowTextW(window_, label.c_str()) != FALSE,
            "real WGC marker update failed");
    require(RedrawWindow(
                window_, nullptr, nullptr,
                RDW_ERASE | RDW_INVALIDATE | RDW_UPDATENOW) != FALSE,
            "real WGC marker paint failed");
    require(SUCCEEDED(DwmFlush()), "real WGC marker compositor flush failed");
}

}  // namespace superconnect::windows_android_lab

#endif
