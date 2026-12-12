#include "win/windows_device_home.hpp"
#ifdef _WIN32
#include "win/windows_theme_tokens.generated.hpp"
#include "product/windows_product_composition.hpp"
#include "win/windows_receiver_identity.hpp"
#include "win/windows_product_copy.hpp"
#include "win/windows_source_view.hpp"
#include <algorithm>
#include <string>
#include <iterator>
#include <tuple>

namespace superconnect {
namespace {
COLORREF rgb(std::uint32_t value) { return RGB(value >> 16 & 255, value >> 8 & 255, value & 255); }
void text(HDC dc, HFONT font, RECT bounds, const wchar_t* value, COLORREF color) {
    auto old = SelectObject(dc, font); SetTextColor(dc, color); SetBkMode(dc, TRANSPARENT);
    DrawTextW(dc, value, -1, &bounds, DT_LEFT | DT_WORDBREAK | DT_NOPREFIX);
    SelectObject(dc, old);
}
}
LRESULT CALLBACK WindowsDeviceHome::panel_proc(HWND panel, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_COMMAND) return SendMessageW(GetParent(panel), msg, wp, lp);
    if (msg == WM_ERASEBKGND) {
        RECT area{}; GetClientRect(panel,&area); auto brush=CreateSolidBrush(rgb(theme::canvasRgb));
        FillRect(reinterpret_cast<HDC>(wp),&area,brush); DeleteObject(brush); return 1;
    }
    if (msg == WM_CTLCOLORSTATIC || msg == WM_CTLCOLORBTN || msg == WM_CTLCOLOREDIT)
        return SendMessageW(GetParent(panel), msg, wp, lp);
    return DefWindowProcW(panel, msg, wp, lp);
}
bool WindowsDeviceHome::create(HWND window) {
    window_ = window;
    const int dpi = GetDpiForWindow(window);
    body_ = CreateFontW(-MulDiv(15, dpi, 96), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE,
        DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Segoe UI");
    title_ = CreateFontW(-MulDiv(28, dpi, 96), 0, 0, 0, FW_SEMIBOLD, FALSE, FALSE, FALSE,
        DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Segoe UI");
    canvas_ = CreateSolidBrush(rgb(theme::canvasRgb));
    using namespace receiver_display;
    const wchar_t* labels[]{windows_product_copy(copyKeyDevices), windows_product_copy(copyKeySendThisDevice),
        windows_product_copy(copyKeyReceiveScreen), L"连接帮助", L"打开镜像窗口"};
    static_assert(std::size(labels) == std::tuple_size_v<decltype(buttons_)>);
    for (int i = 0; i <= mirrorCommand - devicesCommand; ++i) {
        buttons_[i] = CreateWindowExW(0, L"BUTTON", labels[i], WS_CHILD | WS_VISIBLE | WS_TABSTOP,
            0, 0, 0, 0, window, reinterpret_cast<HMENU>(static_cast<INT_PTR>(devicesCommand + i)),
            GetModuleHandleW(nullptr), nullptr);
        if (!buttons_[i]) return false;
        SendMessageW(buttons_[i], WM_SETFONT, reinterpret_cast<WPARAM>(body_), TRUE);
    }
    WNDCLASSW wc{}; wc.lpfnWndProc = panel_proc; wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = L"SuperconnectTaskPanel"; wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    RegisterClassW(&wc);
    sendPanel_ = CreateWindowExW(WS_EX_CONTROLPARENT, wc.lpszClassName, L"", WS_CHILD,
        0, 0, 0, 0, window, nullptr, wc.hInstance, nullptr);
    if (!sendPanel_) return false;
    layout(); return true;
}
void WindowsDeviceHome::destroy() {
    if (sendPanel_) DestroyWindow(sendPanel_);
    sendPanel_ = nullptr;
    for (auto& button : buttons_) { if (button) DestroyWindow(button); button = nullptr; }
    if (body_) DeleteObject(body_); if (title_) DeleteObject(title_); if (canvas_) DeleteObject(canvas_);
    body_ = title_ = nullptr; canvas_ = nullptr; window_ = nullptr;
}
void WindowsDeviceHome::layout() {
    if (!window_) return;
    RECT client{}; GetClientRect(window_, &client);
    const auto s = [&](int value) { return MulDiv(value, GetDpiForWindow(window_), 96); };
    for (int i = 0; i <= helpCommand - devicesCommand; ++i) {
        MoveWindow(buttons_[i], s(20), s(108 + 58 * i), s(160), s(theme::controlMinHeight), TRUE);
    }
    MoveWindow(buttons_.back(), s(224), s(300), s(240), s(44), TRUE);
    MoveWindow(sendPanel_, s(208), s(156), std::max(1L, client.right - s(232)),
        std::max(1L, client.bottom - s(176)), TRUE);
    EnumChildWindows(sendPanel_, [](HWND child, LPARAM font) -> BOOL {
        SendMessageW(child, WM_SETFONT, font, TRUE); return TRUE;
    }, reinterpret_cast<LPARAM>(body_));
    ShowWindow(sendPanel_, page_ == WindowsHomePage::send ? SW_SHOW : SW_HIDE);
    ShowWindow(buttons_.back(), page_ == WindowsHomePage::receive || page_ == WindowsHomePage::devices
        ? SW_SHOW : SW_HIDE);
}
bool WindowsDeviceHome::command(int id) {
    if (id < devicesCommand || id > helpCommand) return false;
    page_ = static_cast<WindowsHomePage>(id - devicesCommand);
    layout(); InvalidateRect(window_, nullptr, TRUE); return true;
}
void WindowsDeviceHome::refresh(const ReceiverPresentationSnapshot& receiver,
    WindowsSourceRuntimeState source) {
    // The hub shows only the receiver's readiness and video presence. Keep
    // per-frame progress and diagnostics confined to the mirror window.
    const bool changed = receiver_.listenerReady != receiver.listenerReady
        || receiver_.shows_video() != receiver.shows_video() || source_ != source;
    receiver_ = receiver;
    source_ = source;
    if (changed && window_) InvalidateRect(window_, nullptr, FALSE);
}
bool WindowsDeviceHome::control_color(UINT message, HDC dc, LRESULT& result) const {
    if (message != WM_CTLCOLORSTATIC && message != WM_CTLCOLORBTN && message != WM_CTLCOLOREDIT) return false;
    SetTextColor(dc, rgb(theme::primaryTextRgb)); SetBkColor(dc, rgb(theme::canvasRgb));
    result = reinterpret_cast<LRESULT>(canvas_); return true;
}
const wchar_t* WindowsDeviceHome::summary_text() const noexcept {
    if (page_ == WindowsHomePage::send) {
        return windows_source_state_text(source_);
    }
    if (source_ != WindowsSourceRuntimeState::idle) return windows_source_state_text(source_);
    if (receiver_.shows_video()) return L"其他设备 → 本机 · 画面在独立镜像窗口中。";
    return receiver_.listenerReady ? L"接收已就绪 · 等待其他设备连接。" : L"接收暂未就绪，请查看连接帮助。";
}
void WindowsDeviceHome::paint(HDC dc) {
    RECT client{}; GetClientRect(window_, &client); FillRect(dc, &client, canvas_);
    const auto s = [&](int value) { return MulDiv(value, GetDpiForWindow(window_), 96); };
    RECT sidebar{0,0,s(192),client.bottom}; auto brush = CreateSolidBrush(rgb(theme::sidebarRgb));
    FillRect(dc, &sidebar, brush); DeleteObject(brush);
    text(dc, body_, {s(20),s(38),s(190),s(95)},
        windows_product_composition().productName, rgb(theme::accentRgb));
    const wchar_t* headings[]{L"连接设备", L"投出本机", L"接收画面", L"连接帮助"};
    const auto heading = headings[static_cast<int>(page_)];
    text(dc, title_, {s(232),s(40),client.right-s(24),s(84)}, heading, rgb(theme::primaryTextRgb));
    text(dc, body_, {s(232),s(100),client.right-s(24),s(152)}, summary_text(), rgb(theme::secondaryTextRgb));
    if (page_ == WindowsHomePage::devices || page_ == WindowsHomePage::receive) {
        const auto name = windows_wide(windows_device_name());
        std::wstring detail = L"本机：" + name
            + L"\n请让接收设备准备就绪，再到“投出本机”输入它的地址。"
              L"\n暂不支持自动发现设备。";
        const auto& runtime = windows_product_runtime_composition();
        if (runtime.profile
                == WindowsRuntimeProfile::windowsLinuxDevelopmentInternal) {
            detail.append(L"\nWindows-Linux 开发接收地址：127.0.0.1:");
            detail.append(std::to_wstring(runtime.receiverPort));
            detail.append(L"（仅本机可连接）");
        } else {
            detail.append(L"\n接收端口 TCP ");
            detail.append(std::to_wstring(runtime.receiverPort));
        }
        text(dc, body_, {s(232),s(180),client.right-s(24),s(288)}, detail.c_str(), rgb(theme::primaryTextRgb));
        text(dc, body_, {s(232),s(370),client.right-s(24),client.bottom-s(30)},
            L"投出本机：选择显示器，发送仅查看画面。\n接收画面：配对后在独立窗口查看；控制默认关闭。", rgb(theme::secondaryTextRgb));
    }
    if (page_ == WindowsHomePage::help) text(dc, body_, {s(232),s(180),client.right-s(24),client.bottom-s(32)},
        L"两端都要打开 Superconnect，并使用彼此可达的网络。投出时输入接收设备的 IP 地址。首次配对请核对设备名称，只同意认识的设备。\n\n"
        L"投出本机仅分享选定显示器的画面。接收时默认只读，只有对端允许后才能开启控制。\n\n"
        L"镜像快捷键\nF8 开关手机控制，右 Alt 释放输入，F11 全屏，Esc 返回，F12 查看诊断。",
        rgb(theme::primaryTextRgb));
}
} // namespace superconnect
#endif
