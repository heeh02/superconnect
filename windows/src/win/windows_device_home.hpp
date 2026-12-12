#pragma once
#ifdef _WIN32
#include "win/windows_receiver_server.hpp"
#include "win/windows_source_runtime.hpp"
#include <windows.h>
#include <array>

namespace superconnect {
enum class WindowsHomePage { devices, send, receive, help };
class WindowsDeviceHome final {
public:
    static constexpr int devicesCommand = 6100, sendCommand = 6101, receiveCommand = 6102;
    static constexpr int helpCommand = 6103, mirrorCommand = 6104;
    bool create(HWND window);
    void destroy();
    void layout();
    bool command(int id);
    void refresh(const ReceiverPresentationSnapshot& receiver,
        WindowsSourceRuntimeState source);
    void paint(HDC dc);
    const wchar_t* summary_text() const noexcept;
    HWND send_panel() const noexcept { return sendPanel_; }
    WindowsHomePage page() const noexcept { return page_; }
    bool control_color(UINT message, HDC dc, LRESULT& result) const;
private:
    static LRESULT CALLBACK panel_proc(HWND, UINT, WPARAM, LPARAM);
    HWND window_ = nullptr;
    std::array<HWND, 5> buttons_{};
    HWND sendPanel_ = nullptr;
    HFONT body_ = nullptr, title_ = nullptr;
    HBRUSH canvas_ = nullptr;
    WindowsHomePage page_ = WindowsHomePage::devices;
    ReceiverPresentationSnapshot receiver_;
    WindowsSourceRuntimeState source_ = WindowsSourceRuntimeState::idle;
};
} // namespace superconnect
#endif
