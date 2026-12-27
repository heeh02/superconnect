#pragma once

#ifdef _WIN32
#include <d3d11.h>
#include <windows.graphics.capture.interop.h>
#include <winrt/Windows.Graphics.Capture.h>
#include <optional>

namespace superconnect::capture_targets {
namespace capture = winrt::Windows::Graphics::Capture;

struct MonitorOrientation {
    DXGI_MODE_ROTATION rotation = DXGI_MODE_ROTATION_IDENTITY;
};

inline std::optional<MonitorOrientation> monitor_orientation(HMONITOR monitor) {
    if (monitor == nullptr) return std::nullopt;
    MONITORINFOEXW monitorInfo{};
    monitorInfo.cbSize = sizeof(monitorInfo);
    if (!GetMonitorInfoW(monitor, &monitorInfo)) return std::nullopt;
    DEVMODEW displayMode{};
    displayMode.dmSize = sizeof(displayMode);
    MonitorOrientation result;
    if (EnumDisplaySettingsW(
            monitorInfo.szDevice, ENUM_CURRENT_SETTINGS, &displayMode)
        && (displayMode.dmFields & DM_DISPLAYORIENTATION) != 0) {
        switch (displayMode.dmDisplayOrientation) {
        case DMDO_90:
            result.rotation = DXGI_MODE_ROTATION_ROTATE90;
            break;
        case DMDO_180:
            result.rotation = DXGI_MODE_ROTATION_ROTATE180;
            break;
        case DMDO_270:
            result.rotation = DXGI_MODE_ROTATION_ROTATE270;
            break;
        default:
            result.rotation = DXGI_MODE_ROTATION_IDENTITY;
            break;
        }
    }
    return result;
}

inline capture::GraphicsCaptureItem capture_item_for_monitor(HMONITOR monitor) {
    auto factory = winrt::get_activation_factory<capture::GraphicsCaptureItem>();
    auto interop = factory.as<IGraphicsCaptureItemInterop>();
    capture::GraphicsCaptureItem item{nullptr};
    winrt::check_hresult(interop->CreateForMonitor(
        monitor,
        winrt::guid_of<capture::GraphicsCaptureItem>(),
        reinterpret_cast<void**>(winrt::put_abi(item))
    ));
    return item;
}

inline capture::GraphicsCaptureItem capture_item_for_owned_window(HWND window) {
    const auto valid = [window] {
        DWORD process = 0;
        return window && GetWindowThreadProcessId(window, &process)
            && process == GetCurrentProcessId() && GetAncestor(window, GA_ROOT) == window
            && IsWindowVisible(window) && !IsIconic(window);
    };
    if (!valid()) return nullptr;
    const auto factory = winrt::get_activation_factory<capture::GraphicsCaptureItem>();
    const auto interop = factory.as<IGraphicsCaptureItemInterop>();
    capture::GraphicsCaptureItem item{nullptr};
    winrt::check_hresult(interop->CreateForWindow(
        window, winrt::guid_of<capture::GraphicsCaptureItem>(),
        reinterpret_cast<void**>(winrt::put_abi(item))));
    if (!valid()) return nullptr;
    return item;
}

} // namespace superconnect::capture_targets
#endif
