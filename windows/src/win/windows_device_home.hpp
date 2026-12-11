#pragma once
#ifdef _WIN32
#include "win/windows_receiver_server.hpp"
#include "win/windows_source_runtime.hpp"
#include <windows.h>
#include <array>

namespace superconnect {
enum class WindowsHomePage { devices, send, receive, account, help };
class WindowsDeviceHome final {
public:
    static constexpr int devicesCommand = 6100, sendCommand = 6101, receiveCommand = 6102;
    static constexpr int accountCommand = 6103, helpCommand = 6104, mirrorCommand = 6105;
    bool create(HWND window);
    void destroy();
    void layout();
    bool command(int id);
    void refresh(bool allowed, bool sourceAllowed, const ReceiverPresentationSnapshot& receiver,
        WindowsSourceRuntimeState source);
    void paint(HDC dc);
    const wchar_t* summary_text() const noexcept;
    HWND send_panel() const noexcept { return panels_[0]; }
    HWND account_panel() const noexcept { return panels_[1]; }
    WindowsHomePage page() const noexcept { return page_; }
    bool control_color(UINT message, HDC dc, LRESULT& result) const;
private:
    static LRESULT CALLBACK panel_proc(HWND, UINT, WPARAM, LPARAM);
    HWND window_ = nullptr;
    std::array<HWND, 6> buttons_{};
    std::array<HWND, 2> panels_{};
    HFONT body_ = nullptr, title_ = nullptr;
    HBRUSH canvas_ = nullptr;
    WindowsHomePage page_ = WindowsHomePage::devices;
    bool allowed_ = false, sourceAllowed_ = false;
    ReceiverPresentationSnapshot receiver_;
    WindowsSourceRuntimeState source_ = WindowsSourceRuntimeState::idle;
};
} // namespace superconnect
#endif
