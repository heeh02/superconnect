#pragma once

#ifdef _WIN32
#include "win/windows_discovery_browser.hpp"

namespace superconnect {

// Modeless, owned by the device hub. The only output is an address edit.
// There is deliberately no Share, approval, or session callback here.
class WindowsDiscoveryWindow final {
public:
    static constexpr int listControl = 5210;
    static constexpr int useControl = 5211;
    explicit WindowsDiscoveryWindow(WindowsDiscoveryApi api = {}) noexcept : browser_(api) {}
    ~WindowsDiscoveryWindow() { close(); }
    [[nodiscard]] bool open(HWND edit);
    void close() noexcept;
    [[nodiscard]] HWND hwnd() const noexcept { return window_; }

private:
    static LRESULT CALLBACK proc(HWND, UINT, WPARAM, LPARAM);
    [[nodiscard]] bool usable() const noexcept;
    bool create_controls();
    void layout();
    void refresh();
    void use_selection();
    void release() noexcept;

    WindowsDiscoveryBrowser browser_;
    std::vector<WindowsDiscoveryChoice> choices_;
    HWND window_ = nullptr;
    HWND edit_ = nullptr;
    HWND list_ = nullptr;
    HWND hint_ = nullptr;
    HWND use_ = nullptr;
    HWND cancel_ = nullptr;
    HFONT font_ = nullptr;
};

} // namespace superconnect
#endif
