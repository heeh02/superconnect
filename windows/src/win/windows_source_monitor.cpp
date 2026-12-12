#include "win/windows_source_view.hpp"

#ifdef _WIN32

#include <algorithm>

namespace superconnect {
namespace {

BOOL CALLBACK monitor_callback(HMONITOR monitor, HDC, LPRECT, LPARAM data) {
    auto* output = reinterpret_cast<std::vector<WindowsSourceMonitorOption>*>(data);
    if (output == nullptr) return TRUE;

    MONITORINFOEXW info{};
    info.cbSize = sizeof(info);
    if (!GetMonitorInfoW(monitor, &info)) return TRUE;

    DEVMODEW mode{};
    mode.dmSize = sizeof(mode);
    if (!EnumDisplaySettingsW(info.szDevice, ENUM_CURRENT_SETTINGS, &mode)) return TRUE;

    // The current display mode is the capture-size authority. Keep its width/height ordering
    // exactly as reported alongside the orientation; never swap dimensions for rotated modes.
    const auto width = mode.dmPelsWidth;
    const auto height = mode.dmPelsHeight;
    if (width == 0 || height == 0) {
        return TRUE;
    }
    DXGI_MODE_ROTATION rotation = DXGI_MODE_ROTATION_IDENTITY;
    switch (mode.dmDisplayOrientation) {
    case DMDO_90: rotation = DXGI_MODE_ROTATION_ROTATE90; break;
    case DMDO_180: rotation = DXGI_MODE_ROTATION_ROTATE180; break;
    case DMDO_270: rotation = DXGI_MODE_ROTATION_ROTATE270; break;
    default: break;
    }
    output->push_back({
        monitor,
        static_cast<std::uint32_t>(width),
        static_cast<std::uint32_t>(height),
        rotation,
        info.szDevice,
    });
    return TRUE;
}

}  // namespace

std::vector<WindowsSourceMonitorOption> WindowsSourceView::enumerate_monitors() {
    std::vector<WindowsSourceMonitorOption> result;
    EnumDisplayMonitors(nullptr, nullptr, monitor_callback, reinterpret_cast<LPARAM>(&result));
    return result;
}

bool WindowsSourceView::monitor_available(const WindowsSourceMonitorSelection& expected) {
    const auto current = enumerate_monitors();
    return std::find(current.begin(), current.end(), expected) != current.end();
}

}  // namespace superconnect
#endif
