#include "windows_android_wgc_capture.hpp"

#ifdef _WIN32

#include <dwmapi.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <iostream>
#include <thread>
#include <condition_variable>
#include <limits>
#include <mutex>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

namespace superconnect::windows_android_lab {
namespace {

LRESULT CALLBACK test_window_proc(HWND window, UINT message, WPARAM wp, LPARAM lp) {
    if (message == WM_ERASEBKGND) return 1;
    if (message == WM_LBUTTONUP) {
        DestroyWindow(window);
        return 0;
    }
    if (message != WM_PAINT) return DefWindowProcW(window, message, wp, lp);
    PAINTSTRUCT paint{};
    HDC dc = BeginPaint(window, &paint);
    RECT area{};
    GetClientRect(window, &area);
    const auto brush = static_cast<HBRUSH>(GetStockObject(DC_BRUSH));
    SetDCBrushColor(dc, RGB(22, 37, 56));
    FillRect(dc, &area, brush);
    SetTextColor(dc, RGB(246, 247, 249));
    SetBkMode(dc, TRANSPARENT);
    auto previous = SelectObject(dc, GetStockObject(DEFAULT_GUI_FONT));
    wchar_t label[128]{};
    GetWindowTextW(window, label, static_cast<int>(std::size(label)));
    DrawTextW(dc, label, -1, &area, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
    const auto tick = static_cast<LONG>(GetWindowLongPtrW(window, GWLP_USERDATA));
    const auto x = 16 + tick * 7 % std::max(1L, area.right - 96);
    RECT bar{x, area.bottom - 80, x + 64, area.bottom - 56};
    SetDCBrushColor(dc, RGB(82, 218, 174));
    FillRect(dc, &bar, brush);
    SelectObject(dc, previous);
    EndPaint(window, &paint);
    return 0;
}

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

RealWgcMarkerWindow::RealWgcMarkerWindow(const RealWgcMonitor* selected, bool fullHd) {
    if (!selected) {
        windowOnly_ = true;
        WNDCLASSW wc{};
        wc.lpfnWndProc = test_window_proc;
        wc.hInstance = GetModuleHandleW(nullptr);
        wc.lpszClassName = L"SuperconnectLabOwnedCapture";
        wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
        require(RegisterClassW(&wc) || GetLastError() == ERROR_CLASS_ALREADY_EXISTS,
                "test window class registration failed");
        const auto width = fullHd ? hdWidth : testWidth;
        const auto height = fullHd ? hdHeight : testHeight;
        RECT work{};
        require(SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0)
                && work.right - work.left >= width + 32 && work.bottom - work.top >= height + 32,
                "requested test window does not fit the work area");
        window_ = CreateWindowExW(
            WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, wc.lpszClassName,
            L"Superconnect  /  WGC test window only  /  Click to stop",
            WS_POPUP | WS_VISIBLE, work.right - width - 16, work.bottom - height - 16, width, height,
            nullptr, nullptr, wc.hInstance, nullptr);
        require(window_ != nullptr, "test window creation failed");
        UpdateWindow(window_);
        return;
    }
    const auto& monitor = *selected;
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
    require(IsWindow(window_) && IsWindowVisible(window_) && !IsIconic(window_),
            "test marker closed or hidden");
    SetWindowLongPtrW(window_, GWLP_USERDATA, static_cast<LONG_PTR>(count));
    const auto label = std::wstring(windowOnly_
        ? L"Superconnect  /  WGC test window only  /  Click to stop  /  "
        : L"SC Desktop Lab  /  ")
        + std::to_wstring(count);
    require(SetWindowTextW(window_, label.c_str()) != FALSE,
            "real WGC marker update failed");
    require(RedrawWindow(
                window_, nullptr, nullptr,
                RDW_ERASE | RDW_INVALIDATE | RDW_UPDATENOW) != FALSE,
            "real WGC marker paint failed");
    require(SUCCEEDED(DwmFlush()), "real WGC marker compositor flush failed");
}

int check_owned_window_capture() {
    using namespace std::chrono_literals;
    using Clock = std::chrono::steady_clock;
    require_real_wgc_interactive_session();
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    require(SUCCEEDED(CoInitializeEx(nullptr, COINIT_MULTITHREADED)), "MTA unavailable");
    struct Apartment { ~Apartment() { CoUninitialize(); } } apartment;
    RealWgcMarkerWindow marker;
    std::atomic<unsigned> frames = 0, terminals = 0, active = 0;
    std::atomic<bool> error = false;
    WindowsSourceCapture capture;
    require(!capture.start_owned_window(nullptr, 1, [](WindowsSourceFrame) {}),
            "null window must fail closed");
    require(!capture.start_owned_window(GetDesktopWindow(), 1, [](WindowsSourceFrame) {}),
            "desktop must fail closed");
    std::uint64_t tick = 0;
    for (unsigned iteration = 1; iteration <= 5; ++iteration) {
        active = iteration;
        const auto initial = frames.load();
        // Deliberately reuse a generation. An old delegate may never dispatch
        // into a new registration, even when the owner's counter is reused.
        require(capture.start_owned_window(marker.handle(), 1,
            [&, iteration](WindowsSourceFrame frame) {
                if (active != iteration || frame.generation != 1 || !frame.texture
                    || frame.width != RealWgcMarkerWindow::testWidth
                    || frame.height != RealWgcMarkerWindow::testHeight) error = true;
                ++frames;
            }, [&](std::uint64_t) { ++terminals; }, 60), "owned window capture failed");
        const auto deadline = Clock::now() + 5s;
        while (frames < initial + 4 && !error && !terminals && Clock::now() < deadline) {
            marker.advance_and_flush(++tick);
            std::this_thread::sleep_for(15ms);
        }
        require(frames >= initial + 4 && !error && !terminals, "invalid owned-window frames");
        if (iteration == 5) {
            require(DestroyWindow(marker.handle()) != FALSE, "test window close failed");
            const auto end = Clock::now() + 5s;
            // WGC may schedule closure on the HWND owner's message queue.
            // Continue dispatching until that event has crossed the callback fence.
            while (!terminals && Clock::now() < end) {
                MSG message{};
                while (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) {
                    TranslateMessage(&message);
                    DispatchMessageW(&message);
                }
                MsgWaitForMultipleObjects(0, nullptr, FALSE, 10, QS_ALLINPUT);
            }
            std::cout << "CLOSE frames=" << frames << " terminal=" << terminals
                      << " running=" << capture.running() << std::endl;
            require(terminals == 1 && !capture.running(), "window closure must terminate once");
        }
        require(capture.stop_and_drain() && !capture.running(), "capture did not stop");
        active = 0;
        const auto drained = frames.load();
        std::this_thread::sleep_for(50ms);
        require(drained == frames && !error, "frame callback escaped drain");
    }
    std::cout << "PASS ownedWindow=1 desktop=0 width=" << RealWgcMarkerWindow::testWidth
              << " height=" << RealWgcMarkerWindow::testHeight << " restarts=4 frames=" << frames
              << " terminal=" << terminals << " idle=1" << std::endl;
    return 0;
}

}  // namespace superconnect::windows_android_lab

#endif
