#pragma once

#ifdef _WIN32

#include "presentation/receiver_layout.hpp"

#include <windows.h>

namespace superconnect {

/// Owns only Win32 window effects and the typed window-mode model. It has no commercial or
/// protocol authority; an edge affordance is discoverability while Escape remains accessible.
class WindowsWindowController final {
public:
    [[nodiscard]] ReceiverWindowModel& model() noexcept { return model_; }
    [[nodiscard]] const ReceiverWindowModel& model() const noexcept { return model_; }
    void apply(HWND window, ReceiverWindowCommand command) noexcept;
    void leave_fullscreen_if_needed(HWND window) noexcept;
    static void initialize_window(HWND window) noexcept;
    void media_configured(HWND window, int width, int height) noexcept;
    void apply_minimum(HWND window, MINMAXINFO* limits) const noexcept;

private:
    ReceiverWindowModel model_;
    WINDOWPLACEMENT windowedPlacement_{sizeof(WINDOWPLACEMENT)};
    DWORD windowedStyle_ = 0;
    int mediaWidth_ = 0;
    int mediaHeight_ = 0;
    bool pendingMediaResize_ = false;
};

}  // namespace superconnect

#endif
