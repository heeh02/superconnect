#include "win/windows_discovery_window.hpp"

#ifdef _WIN32
#include "win/windows_theme_tokens.generated.hpp"

#include <algorithm>

namespace superconnect {
namespace {
constexpr UINT_PTR pollTimer = 1;
constexpr DWORD style = WS_POPUP | WS_CAPTION | WS_SYSMENU;
constexpr DWORD extended = WS_EX_CONTROLPARENT | WS_EX_DLGMODALFRAME;
constexpr auto className = L"SuperconnectReceiverLookup";

int selected(HWND list) {
    return static_cast<int>(SendMessageW(list, LB_GETCURSEL, 0, 0));
}
} // namespace

bool WindowsDiscoveryWindow::usable() const noexcept {
    return IsWindow(edit_) && IsWindowVisible(edit_) && IsWindowEnabled(edit_)
        && IsWindowEnabled(GetAncestor(edit_, GA_ROOT)) && !IsIconic(GetAncestor(edit_, GA_ROOT));
}

bool WindowsDiscoveryWindow::open(HWND edit) {
    if (window_ && browser_.active() && edit == edit_) {
        SetActiveWindow(window_);
        return true;
    }
    // A fresh explicit click can restart an expired or unavailable lookup.
    if (window_) close();
    edit_ = edit;
    if (!usable()) return false;
    const auto owner = GetAncestor(edit_, GA_ROOT);
    WNDCLASSW wc{};
    wc.lpfnWndProc = proc;
    wc.lpszClassName = className;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = GetSysColorBrush(COLOR_BTNFACE);
    if (!RegisterClassW(&wc) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) return false;
    const auto dpi = std::max(96U, GetDpiForWindow(owner));
    RECT bounds{0, 0, MulDiv(544, dpi, 96), MulDiv(354, dpi, 96)};
    if (!AdjustWindowRectExForDpi(&bounds, style, FALSE, extended, dpi)) return false;
    RECT parent{};
    MONITORINFO monitor{sizeof(MONITORINFO)};
    if (!GetWindowRect(owner, &parent) || !GetMonitorInfoW(
            MonitorFromWindow(owner, MONITOR_DEFAULTTONEAREST), &monitor)) return false;
    const auto& work = monitor.rcWork;
    const auto width = std::min(bounds.right - bounds.left, work.right - work.left);
    const auto height = std::min(bounds.bottom - bounds.top, work.bottom - work.top);
    const auto x = std::clamp((parent.left + parent.right - width) / 2, work.left, work.right - width);
    const auto y = std::clamp((parent.top + parent.bottom - height) / 2, work.top, work.bottom - height);
    if (!CreateWindowExW(extended, className, L"查找接收设备", style, x, y, width, height,
            owner, nullptr, wc.hInstance, this)) return false;
    ShowWindow(window_, SW_SHOW);
    SetFocus(list_);
    return true;
}

bool WindowsDiscoveryWindow::create_controls() {
    const auto child = [this](const wchar_t* kind, const wchar_t* text, DWORD flags, int id) {
        return CreateWindowExW(id == listControl ? WS_EX_CLIENTEDGE : 0, kind, text,
            WS_CHILD | WS_VISIBLE | flags, 0, 0, 0, 0, window_,
            reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)), GetModuleHandleW(nullptr), nullptr);
    };
    hint_ = child(L"STATIC", L"正在查找同一局域网的接收设备。请确认对方已开启无线接收。", SS_LEFT, 0);
    list_ = child(L"LISTBOX", nullptr, LBS_NOTIFY | LBS_NOINTEGRALHEIGHT
        | WS_TABSTOP | WS_VSCROLL | WS_HSCROLL, listControl);
    use_ = child(L"BUTTON", L"填入地址", BS_PUSHBUTTON | WS_TABSTOP | WS_DISABLED, useControl);
    cancel_ = child(L"BUTTON", L"取消", BS_PUSHBUTTON | WS_TABSTOP, IDCANCEL);
    if (!hint_ || !list_ || !use_ || !cancel_) return false;
    layout();
    if (!browser_.start()) {
        SetWindowTextW(hint_, L"暂时无法查找设备。请检查网络连接，或手动输入接收地址。");
        return true;
    }
    return SetTimer(window_, pollTimer, 150, nullptr) != 0;
}

void WindowsDiscoveryWindow::layout() {
    RECT client{};
    GetClientRect(window_, &client);
    const auto dpi = std::max(96U, GetDpiForWindow(window_));
    const auto s = [dpi](int value) { return MulDiv(value, dpi, 96); };
    const int left = s(theme::padding);
    const int top = s(72);
    const int width = std::max(1, static_cast<int>(client.right) - left * 2);
    const int bottom = static_cast<int>(client.bottom) - left - s(theme::controlMinHeight);
    const int button = std::min(s(128), std::max(1, (width - s(theme::gap)) / 2));
    const auto font = CreateFontW(-s(theme::bodySize), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE,
        DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
        DEFAULT_PITCH, L"Microsoft YaHei UI");
    if (font) {
        for (auto child : {hint_, list_, use_, cancel_})
            SendMessageW(child, WM_SETFONT, reinterpret_cast<WPARAM>(font), TRUE);
        if (font_) DeleteObject(font_);
        font_ = font;
    }
    MoveWindow(hint_, left, left, width, top - left, TRUE);
    MoveWindow(list_, left, top, width, std::max(1, bottom - top - s(theme::gap)), TRUE);
    MoveWindow(use_, left + width - 2 * button - s(theme::gap), bottom, button,
        s(theme::controlMinHeight), TRUE);
    MoveWindow(cancel_, left + width - button, bottom, button, s(theme::controlMinHeight), TRUE);
}

void WindowsDiscoveryWindow::refresh() {
    if (!usable()) { close(); return; }
    auto next = browser_.poll();
    if (!browser_.active()) {
        KillTimer(window_, pollTimer);
        SetWindowTextW(hint_, L"查找已结束。可重新查找，或手动输入接收地址。");
    }
    if (choices_ == next) return;
    const int previous = selected(list_);
    int restore = LB_ERR;
    int extent = 0;
    SendMessageW(list_, LB_RESETCONTENT, 0, 0);
    for (const auto& entry : next) {
        const auto line = entry.endpoint + L"    " + entry.label;
        const auto row = SendMessageW(list_, LB_ADDSTRING, 0, reinterpret_cast<LPARAM>(line.c_str()));
        if (row == LB_ERR || row == LB_ERRSPACE) { close(); return; }
        if (previous >= 0 && static_cast<std::size_t>(previous) < choices_.size()
            && entry == choices_[previous]) restore = static_cast<int>(row);
        const auto width = SendMessageW(list_, LB_GETTEXTLEN, row, 0);
        if (width > 0) extent = std::max(extent, static_cast<int>(width));
    }
    choices_ = std::move(next);
    SendMessageW(list_, LB_SETHORIZONTALEXTENT,
        MulDiv(extent * theme::bodySize, GetDpiForWindow(window_), 96), 0);
    SendMessageW(list_, LB_SETCURSEL, restore, 0);
    EnableWindow(use_, restore != LB_ERR);
    if (browser_.active()) SetWindowTextW(hint_, choices_.empty()
        ? L"正在查找同一局域网的接收设备。请确认对方已开启无线接收。"
        : L"请选择要填入的地址。设备名未经验证，连接时仍需核对对方身份。");
}

void WindowsDiscoveryWindow::use_selection() {
    const int row = selected(list_);
    if (!usable() || row < 0 || static_cast<std::size_t>(row) >= choices_.size()) return;
    const auto address = browser_.take(choices_[row]);
    if (!address) { refresh(); return; }
    const auto edit = edit_;
    close();
    if (IsWindow(edit) && IsWindowVisible(edit) && IsWindowEnabled(edit)) {
        SetWindowTextW(edit, address->c_str());
        SetFocus(edit);
    }
}

void WindowsDiscoveryWindow::release() noexcept {
    KillTimer(window_, pollTimer);
    browser_.cancel();
    choices_.clear();
    if (font_) DeleteObject(font_);
    font_ = nullptr;
    edit_ = list_ = hint_ = use_ = cancel_ = window_ = nullptr;
}

void WindowsDiscoveryWindow::close() noexcept {
    if (window_) DestroyWindow(window_);
    browser_.cancel();
}

LRESULT CALLBACK WindowsDiscoveryWindow::proc(HWND window, UINT msg, WPARAM wp, LPARAM lp) {
    auto* self = reinterpret_cast<WindowsDiscoveryWindow*>(GetWindowLongPtrW(window, GWLP_USERDATA));
    if (msg == WM_NCCREATE) {
        self = static_cast<WindowsDiscoveryWindow*>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams);
        self->window_ = window;
        SetWindowLongPtrW(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
    }
    if (!self) return DefWindowProcW(window, msg, wp, lp);
    try {
        switch (msg) {
        case WM_CREATE:
            return self->create_controls() ? 0 : -1;
        case WM_TIMER:
            if (wp == pollTimer) self->refresh();
            return 0;
        case WM_COMMAND:
            if (LOWORD(wp) == IDCANCEL) self->close();
            else if ((LOWORD(wp) == useControl || LOWORD(wp) == IDOK)
                && HIWORD(wp) == BN_CLICKED) self->use_selection();
            else if (LOWORD(wp) == listControl && HIWORD(wp) == LBN_SELCHANGE)
                EnableWindow(self->use_, selected(self->list_) != LB_ERR);
            return 0;
        case WM_DPICHANGED: {
            const auto* bounds = reinterpret_cast<RECT*>(lp);
            SetWindowPos(window, nullptr, bounds->left, bounds->top,
                bounds->right - bounds->left, bounds->bottom - bounds->top, SWP_NOZORDER | SWP_NOACTIVATE);
            self->layout();
            return 0;
        }
        case WM_CLOSE:
            self->close();
            return 0;
        case WM_NCDESTROY:
            SetWindowLongPtrW(window, GWLP_USERDATA, 0);
            self->release();
            break;
        }
    } catch (...) {
        if (msg == WM_CREATE) return -1;
        self->close();
        return 0;
    }
    return DefWindowProcW(window, msg, wp, lp);
}

} // namespace superconnect
#endif
