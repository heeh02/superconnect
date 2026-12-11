#include "win/windows_window_controller.hpp"
#include "presentation/receiver_content_geometry.hpp"

#ifdef _WIN32

#include <windows.h>
#include <algorithm>

namespace superconnect {
namespace {

RECT work_area(HWND window) noexcept {
    MONITORINFO monitor{sizeof(MONITORINFO)};
    if (!GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST), &monitor))
        return {};
    return monitor.rcWork;
}

RECT frame_size(HWND window) noexcept {
    RECT frame{};
    AdjustWindowRectExForDpi(&frame, static_cast<DWORD>(GetWindowLongPtrW(window, GWL_STYLE)),
        GetMenu(window) != nullptr, static_cast<DWORD>(GetWindowLongPtrW(window, GWL_EXSTYLE)), GetDpiForWindow(window));
    return frame;
}

void fit_media(HWND window, int width, int height) noexcept {
    const RECT work = work_area(window);
    if (work.right <= work.left || work.bottom <= work.top) return;
    const auto frame = frame_size(window);
    const int borderWidth = frame.right - frame.left;
    const int borderHeight = frame.bottom - frame.top;
    const unsigned dpi = std::max(96U, GetDpiForWindow(window));
    const int margin = MulDiv(16, dpi, 96);
    const int maxWidth = std::min(MulDiv(width < height ? 360 : 900, dpi, 96),
        static_cast<int>(work.right - work.left) - borderWidth - 2 * margin);
    const int maxHeight = static_cast<int>((work.bottom - work.top) * 84 / 100) - borderHeight;
    const auto content = receiver_content_rect(width, height, maxWidth, maxHeight);
    if (content.width <= 0 || content.height <= 0) return;
    const int outerWidth = content.width + borderWidth;
    const int outerHeight = content.height + borderHeight;
    RECT previous{};
    GetWindowRect(window, &previous);
    const int x = std::clamp(static_cast<int>(previous.left + (previous.right - previous.left - outerWidth) / 2),
        static_cast<int>(work.left) + margin, static_cast<int>(work.right) - margin - outerWidth);
    const int y = std::clamp(static_cast<int>(previous.top + (previous.bottom - previous.top - outerHeight) / 2),
        static_cast<int>(work.top) + margin, static_cast<int>(work.bottom) - margin - outerHeight);
    SetWindowPos(window, nullptr, x, y, outerWidth, outerHeight, SWP_NOACTIVATE | SWP_NOZORDER);
}

}  // namespace

void WindowsWindowController::initialize_window(HWND window) noexcept {
    fit_media(window, 4, 3);
}

void WindowsWindowController::media_configured(HWND window, int width, int height) noexcept {
    if (width <= 0 || height <= 0 || width > 16384 || height > 16384
        || (width == mediaWidth_ && height == mediaHeight_)) return;
    mediaWidth_ = width;
    mediaHeight_ = height;
    pendingMediaResize_ = model_.mode() == ReceiverWindowMode::fullscreen;
    if (!pendingMediaResize_) fit_media(window, width, height);
}

void WindowsWindowController::apply_minimum(HWND window, MINMAXINFO* limits) const noexcept {
    if (!limits) return;
    const auto work = work_area(window);
    const auto frame = frame_size(window);
    const unsigned dpi = std::max(96U, GetDpiForWindow(window));
    int width = receiver_minimum_width(dpi);
    int height = receiver_minimum_height(dpi);
    if (mediaWidth_ > 0 && mediaHeight_ > 0) {
        const int edge = MulDiv(320, dpi, 96);
        const auto minimum = receiver_content_rect(mediaWidth_, mediaHeight_, edge, edge);
        width = minimum.width;
        height = minimum.height;
    }
    limits->ptMinTrackSize.x = std::min<LONG>(width + frame.right - frame.left, work.right - work.left);
    limits->ptMinTrackSize.y = std::min<LONG>(height + frame.bottom - frame.top, work.bottom - work.top);
}

void WindowsWindowController::apply(HWND window, ReceiverWindowCommand command) noexcept {
    if (window == nullptr) return;
    if (command == ReceiverWindowCommand::enterFullscreen) {
        windowedStyle_ = static_cast<DWORD>(GetWindowLongPtrW(window, GWL_STYLE));
        GetWindowPlacement(window, &windowedPlacement_);
        MONITORINFO monitor{sizeof(MONITORINFO)};
        GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST), &monitor);
        SetWindowLongPtrW(window, GWL_STYLE, windowedStyle_ & ~WS_OVERLAPPEDWINDOW);
        SetWindowPos(
            window, HWND_TOP,
            monitor.rcMonitor.left, monitor.rcMonitor.top,
            monitor.rcMonitor.right - monitor.rcMonitor.left,
            monitor.rcMonitor.bottom - monitor.rcMonitor.top,
            SWP_FRAMECHANGED | SWP_NOOWNERZORDER
        );
    } else if (command == ReceiverWindowCommand::leaveFullscreen) {
        SetWindowLongPtrW(window, GWL_STYLE, windowedStyle_);
        SetWindowPlacement(window, &windowedPlacement_);
        SetWindowPos(
            window, nullptr, 0, 0, 0, 0,
            SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER
        );
        if (pendingMediaResize_) {
            pendingMediaResize_ = false;
            fit_media(window, mediaWidth_, mediaHeight_);
        }
    }
}

void WindowsWindowController::leave_fullscreen_if_needed(HWND window) noexcept {
    if (model_.mode() == ReceiverWindowMode::fullscreen) {
        apply(window, model_.press_escape());
    }
}

}  // namespace superconnect

#endif
