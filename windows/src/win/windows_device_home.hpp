#pragma once
#ifdef _WIN32
#include "win/windows_receiver_server.hpp"
#include "win/windows_source_runtime.hpp"
#include <windows.h>
#include <array>
#include <string>

namespace superconnect {
enum class WindowsHomePage { devices, send, receive, help, settings };
// Native UI projection only; the shared session owner remains authoritative.
bool windows_receiver_session_in_progress(const ReceiverPresentationSnapshot&) noexcept;
class WindowsDeviceHome final {
public:
    static constexpr int devicesCommand = 6100, sendCommand = 6101, receiveCommand = 6102;
    static constexpr int helpCommand = 6103, mirrorCommand = 6104;
    static constexpr int quickSendCommand = 6105, quickReceiveCommand = 6106;
    static constexpr int refreshCommand = 6107, addressControl = 6108, summaryControl = 6109;
    static constexpr int stopCurrentCommand = 6110;
    static constexpr int settingsCommand = 6111, forgetAllCommand = 6112;
    bool create(HWND window);
    void destroy();
    void layout();
    bool command(int id);
    void refresh(const ReceiverPresentationSnapshot& receiver,
        WindowsSourceRuntimeState source, bool sourcePending = false);
    void paint(HDC dc);
    const wchar_t* summary_text() const noexcept;
    HWND send_panel() const noexcept { return sendPanel_; }
    WindowsHomePage page() const noexcept { return page_; }
    bool control_color(UINT message, HDC dc, HWND control, LRESULT& result) const;
    bool draw_button(const DRAWITEMSTRUCT& item) const;
    void theme_changed();
private:
    static LRESULT CALLBACK panel_proc(HWND, UINT, WPARAM, LPARAM);
    void update_fonts();
    void update_summary();
    void update_stop();
    void refresh_addresses();
    struct Palette {
        COLORREF canvas, sidebar, surface, text, secondary, accent, onAccent, outline, selected;
    } colors_{};
    HWND window_ = nullptr;
    std::array<HWND, 8> buttons_{};
    HWND sendPanel_ = nullptr;
    HWND addresses_ = nullptr, summary_ = nullptr;
    HWND stopCurrent_ = nullptr;
    HWND settings_ = nullptr, forgetAll_ = nullptr;
    HFONT body_ = nullptr, title_ = nullptr, heading_ = nullptr, icon_ = nullptr;
    HBRUSH canvas_ = nullptr, surface_ = nullptr;
    unsigned dpi_ = 0;
    WindowsHomePage page_ = WindowsHomePage::devices;
    ReceiverPresentationSnapshot receiver_;
    WindowsSourceRuntimeState source_ = WindowsSourceRuntimeState::idle;
    bool sourcePending_ = false;
};
} // namespace superconnect
#endif
