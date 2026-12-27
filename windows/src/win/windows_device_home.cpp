#include "win/windows_device_home.hpp"
#ifdef _WIN32
#include "win/windows_theme_tokens.generated.hpp"
#include "product/windows_product_composition.hpp"
#include "win/windows_receiver_identity.hpp"
#include "win/windows_product_copy.hpp"
#include "win/windows_source_view.hpp"

#include <dwmapi.h>

#include <algorithm>
#include <iterator>
#include <string>
#include <tuple>
#include <utility>

namespace superconnect {
namespace {
COLORREF rgb(std::uint32_t value) { return RGB(value >> 16 & 255, value >> 8 & 255, value & 255); }

void text(HDC dc, HFONT font, RECT bounds, const wchar_t* value, COLORREF color,
          UINT format = DT_LEFT | DT_WORDBREAK) {
    const auto old = SelectObject(dc, font);
    SetTextColor(dc, color);
    SetBkMode(dc, TRANSPARENT);
    DrawTextW(dc, value, -1, &bounds, format | DT_NOPREFIX);
    SelectObject(dc, old);
}

void box(HDC dc, RECT bounds, COLORREF fill, COLORREF outline, int diameter) {
    const auto brush = SelectObject(dc, GetStockObject(DC_BRUSH));
    const auto pen = SelectObject(dc, GetStockObject(DC_PEN));
    SetDCBrushColor(dc, fill);
    SetDCPenColor(dc, outline);
    RoundRect(dc, bounds.left, bounds.top, bounds.right, bounds.bottom, diameter, diameter);
    SelectObject(dc, pen);
    SelectObject(dc, brush);
}

HMENU control_id(int id) { return reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)); }
constexpr UINT centered = DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS;
constexpr UINT row = DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS;
} // namespace

bool windows_receiver_session_in_progress(const ReceiverPresentationSnapshot& receiver) noexcept {
    // A listener retry also enters recovering. Only the Core owner assigns
    // a nonzero generation to a peer that can be stopped or switched away.
    if (receiver.generation == 0) return false;
    switch (receiver.phase) {
    case ReceiverPhase::authenticating:
    case ReceiverPhase::awaitingApproval:
    case ReceiverPhase::preparingMedia:
    case ReceiverPhase::awaitingAnchor:
    case ReceiverPhase::streaming:
    case ReceiverPhase::recovering:
    case ReceiverPhase::degraded:
        return true;
    default:
        return false;
    }
}

LRESULT CALLBACK WindowsDeviceHome::panel_proc(HWND panel, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_COMMAND || msg == WM_DRAWITEM || msg == WM_CTLCOLORSTATIC
        || msg == WM_CTLCOLORBTN || msg == WM_CTLCOLOREDIT || msg == WM_CTLCOLORLISTBOX)
        return SendMessageW(GetParent(panel), msg, wp, lp);
    if (msg == WM_ERASEBKGND) {
        RECT area{};
        GetClientRect(panel, &area);
        const auto brush = reinterpret_cast<HBRUSH>(SendMessageW(
            GetParent(panel), WM_CTLCOLORSTATIC, wp, reinterpret_cast<LPARAM>(panel)));
        if (brush) FillRect(reinterpret_cast<HDC>(wp), &area, brush);
        return 1;
    }
    return DefWindowProcW(panel, msg, wp, lp);
}

bool WindowsDeviceHome::create(HWND window) {
    if (!window || window_) return false;
    window_ = window;
    theme_changed();
    using namespace receiver_display;
    const wchar_t* labels[]{
        windows_product_copy(copyKeyDevices), windows_product_copy(copyKeySendThisDevice),
        windows_product_copy(copyKeyReceiveScreen), L"连接帮助", L"打开镜像窗口",
        windows_product_copy(copyKeySendThisDevice), windows_product_copy(copyKeyReceiveScreen),
        L"刷新地址",
    };
    static_assert(std::size(labels) == std::tuple_size_v<decltype(buttons_)>);
    const auto instance = GetModuleHandleW(nullptr);
    // Native tab traversal follows child creation order, including for
    // owner-drawn buttons. Put shortcuts before the mirror action.
    constexpr int tabOrder[]{devicesCommand, sendCommand, receiveCommand, helpCommand,
        quickSendCommand, quickReceiveCommand, mirrorCommand, refreshCommand};
    for (const auto command : tabOrder) {
        const auto i = command - devicesCommand;
        buttons_[i] = CreateWindowExW(0, L"BUTTON", labels[i],
            WS_CHILD | WS_TABSTOP | BS_OWNERDRAW, 0, 0, 0, 0, window,
            control_id(devicesCommand + i), instance, nullptr);
        if (!buttons_[i]) { destroy(); return false; }
        if (command == helpCommand) {
            settings_ = CreateWindowExW(0, L"BUTTON", L"设置",
                WS_CHILD | WS_TABSTOP | BS_OWNERDRAW, 0, 0, 0, 0, window,
                control_id(settingsCommand), instance, nullptr);
            if (!settings_) { destroy(); return false; }
        }
    }
    stopCurrent_ = CreateWindowExW(0, L"BUTTON", L"停止当前会话",
        WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW, 0, 0, 0, 0, window,
        control_id(stopCurrentCommand), instance, nullptr);
    forgetAll_ = CreateWindowExW(0, L"BUTTON", L"清除配对并退出",
        WS_CHILD | WS_TABSTOP | BS_OWNERDRAW, 0, 0, 0, 0, window,
        control_id(forgetAllCommand), instance, nullptr);
    summary_ = CreateWindowExW(0, L"STATIC", summary_text(), WS_CHILD | WS_VISIBLE | SS_LEFT,
        0, 0, 0, 0, window, control_id(summaryControl), instance, nullptr);
    addresses_ = CreateWindowExW(0, L"EDIT", L"",
        WS_CHILD | WS_TABSTOP | ES_READONLY | ES_MULTILINE | ES_NOHIDESEL,
        0, 0, 0, 0, window, control_id(addressControl), instance, nullptr);
    WNDCLASSW wc{};
    wc.lpfnWndProc = panel_proc;
    wc.hInstance = instance;
    wc.lpszClassName = L"SuperconnectTaskPanel";
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    RegisterClassW(&wc);
    sendPanel_ = CreateWindowExW(WS_EX_CONTROLPARENT, wc.lpszClassName, L"",
        WS_CHILD | WS_CLIPCHILDREN, 0, 0, 0, 0, window, nullptr, instance, nullptr);
    if (!sendPanel_ || !summary_ || !addresses_ || !stopCurrent_ || !forgetAll_ || !canvas_ || !surface_) {
        destroy();
        return false;
    }
    update_stop();
    layout();
    return true;
}

void WindowsDeviceHome::destroy() {
    for (auto control : {sendPanel_, addresses_, summary_, stopCurrent_, settings_, forgetAll_})
        if (control) DestroyWindow(control);
    sendPanel_ = addresses_ = summary_ = stopCurrent_ = settings_ = forgetAll_ = nullptr;
    for (auto& button : buttons_) {
        if (button) DestroyWindow(button);
        button = nullptr;
    }
    for (auto font : {body_, title_, heading_, icon_}) if (font) DeleteObject(font);
    for (auto brush : {canvas_, surface_}) if (brush) DeleteObject(brush);
    body_ = title_ = heading_ = icon_ = nullptr;
    canvas_ = surface_ = nullptr;
    window_ = nullptr;
    dpi_ = 0;
}

void WindowsDeviceHome::theme_changed() {
    if (!window_) return;
    HIGHCONTRASTW contrast{sizeof(HIGHCONTRASTW)};
    const bool highContrast = SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(contrast), &contrast, 0)
        && (contrast.dwFlags & HCF_HIGHCONTRASTON);
    DWORD light = 1;
    DWORD size = sizeof(light);
    const BOOL dark = !highContrast && RegGetValueW(HKEY_CURRENT_USER,
        L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
        L"AppsUseLightTheme", RRF_RT_REG_DWORD, nullptr, &light, &size) == ERROR_SUCCESS && !light;
    if (highContrast) {
        colors_ = {GetSysColor(COLOR_WINDOW), GetSysColor(COLOR_WINDOW), GetSysColor(COLOR_WINDOW),
            GetSysColor(COLOR_WINDOWTEXT), GetSysColor(COLOR_WINDOWTEXT), GetSysColor(COLOR_HIGHLIGHT),
            GetSysColor(COLOR_HIGHLIGHTTEXT), GetSysColor(COLOR_WINDOWTEXT), GetSysColor(COLOR_WINDOW)};
    } else if (dark) {
        colors_ = {rgb(0x201D1B), rgb(0x191716), rgb(0x2A2725), rgb(theme::primaryTextDarkRgb),
            rgb(theme::secondaryTextDarkRgb), rgb(0xF4AD86), rgb(0x382015), rgb(0x504843), rgb(0x483124)};
    } else {
        colors_ = {rgb(theme::canvasRgb), rgb(theme::sidebarRgb), rgb(theme::surfaceRgb),
            rgb(theme::primaryTextRgb), rgb(theme::secondaryTextRgb), rgb(theme::accentRgb),
            RGB(255, 255, 255), rgb(theme::outlineRgb), rgb(0xF0DED0)};
    }
    if (canvas_) DeleteObject(canvas_);
    if (surface_) DeleteObject(surface_);
    canvas_ = CreateSolidBrush(colors_.canvas);
    surface_ = CreateSolidBrush(colors_.surface);
#if defined(NTDDI_WIN11_NI)
    // Use only the system-composited frame. No client blur pass or desktop readback.
    DwmSetWindowAttribute(window_, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark, sizeof(dark));
    const DWM_SYSTEMBACKDROP_TYPE material = highContrast ? DWMSBT_NONE : DWMSBT_MAINWINDOW;
    DwmSetWindowAttribute(window_, DWMWA_SYSTEMBACKDROP_TYPE, &material, sizeof(material));
#endif
    RedrawWindow(window_, nullptr, nullptr, RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN);
}

void WindowsDeviceHome::update_fonts() {
    const auto dpi = std::max(GetDpiForWindow(window_), 96U);
    if (dpi == dpi_) return;
    const auto font = [dpi](int size, int weight, const wchar_t* family = L"Microsoft YaHei UI") {
        return CreateFontW(-MulDiv(size, dpi, 96), 0, 0, 0, weight, FALSE, FALSE, FALSE,
            DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
            DEFAULT_PITCH, family);
    };
    const auto old = std::array{body_, title_, heading_, icon_};
    body_ = font(theme::bodySize, FW_NORMAL);
    title_ = font(theme::titleSize, FW_SEMIBOLD);
    heading_ = font(theme::headingSize, FW_SEMIBOLD);
    icon_ = font(22, FW_NORMAL, L"Segoe MDL2 Assets");
    dpi_ = dpi;
    for (auto button : buttons_) SendMessageW(button, WM_SETFONT, reinterpret_cast<WPARAM>(body_), FALSE);
    for (auto control : {summary_, stopCurrent_, settings_, forgetAll_})
        SendMessageW(control, WM_SETFONT, reinterpret_cast<WPARAM>(body_), FALSE);
    SendMessageW(addresses_, WM_SETFONT, reinterpret_cast<WPARAM>(heading_), FALSE);
    // Update all edit, label and combo handles before retiring the old font.
    EnumChildWindows(sendPanel_, [](HWND child, LPARAM value) -> BOOL {
        SendMessageW(child, WM_SETFONT, value, FALSE);
        return TRUE;
    }, reinterpret_cast<LPARAM>(body_));
    for (auto value : old) if (value) DeleteObject(value);
}

void WindowsDeviceHome::layout() {
    if (!window_ || !sendPanel_) return;
    update_fonts();
    RECT client{};
    GetClientRect(window_, &client);
    const auto s = [this](int value) { return MulDiv(value, dpi_, 96); };
    const auto move = [](HWND control, int x, int y, int width, int height, bool visible) {
        SetWindowPos(control, nullptr, x, y, std::max(1, width), std::max(1, height),
            SWP_NOZORDER | SWP_NOACTIVATE | (visible ? SWP_SHOWWINDOW : SWP_HIDEWINDOW));
    };
    const bool compact = client.bottom < s(480);
    const int navigationTop = compact ? 84 : 106, navigationStep = compact ? 48 : 58;
    for (int i = 0; i <= helpCommand - devicesCommand; ++i) {
        move(buttons_[i], s(14), s(navigationTop + navigationStep * i),
             s(164), s(theme::controlMinHeight), true);
    }
    move(settings_, s(14), s(navigationTop + navigationStep * 4),
         s(164), s(theme::controlMinHeight), true);
    move(stopCurrent_, s(14), std::max(0, static_cast<int>(client.bottom) - s(64)),
         s(164), s(theme::controlMinHeight), true);
    const auto left = s(228);
    const int width = client.right - left - s(36);
    const auto gap = s(theme::gap);
    const auto half = (width - gap) / 2;
    const bool devices = page_ == WindowsHomePage::devices;
    const bool receive = page_ == WindowsHomePage::receive;
    move(summary_, left, s(90), width, s(48), true);
    move(buttons_[quickSendCommand - devicesCommand], left, s(150), half, s(196), devices);
    move(buttons_[quickReceiveCommand - devicesCommand], left + half + gap, s(150),
         width - half - gap, s(196), devices);
    move(buttons_[mirrorCommand - devicesCommand], left, s(370), s(182), s(46), receive || devices);
    move(buttons_[refreshCommand - devicesCommand], left + s(196), s(370), s(138), s(46), receive);
    move(addresses_, left + s(20), s(201), width - s(40), s(91), receive);
    move(sendPanel_, left + s(2), s(162), width - s(4), s(298), page_ == WindowsHomePage::send);
    move(forgetAll_, left + s(20), s(330), std::min(width - s(40), s(220)),
         s(theme::controlMinHeight), page_ == WindowsHomePage::settings);
    // The Source form is created after the panel and inherits its current DPI.
    if (const auto field = GetDlgItem(sendPanel_, WindowsSourceView::endpointControl);
        field && SendMessageW(field, WM_GETFONT, 0, 0) != reinterpret_cast<LRESULT>(body_)) {
        EnumChildWindows(sendPanel_, [](HWND child, LPARAM value) -> BOOL {
            SendMessageW(child, WM_SETFONT, value, TRUE);
            return TRUE;
        }, reinterpret_cast<LPARAM>(body_));
    }
}

void WindowsDeviceHome::refresh_addresses() {
    if (!addresses_ || page_ != WindowsHomePage::receive) return;
    const auto& runtime = windows_product_runtime_composition();
    std::wstring value;
    if (sourcePending_ || source_ != WindowsSourceRuntimeState::idle) {
        value = L"停止投出本机后即可接收";
    } else if (!receiver_.listenerReady) {
        value = L"接收暂未就绪，请查看连接帮助";
    } else {
        value = windows_receiver_addresses(runtime.receiverPort, runtime.receiverLoopbackOnly);
        if (value.empty()) value = L"请在 Windows 网络设置中查看 IPv4 地址";
    }
    SetWindowTextW(addresses_, value.c_str());
}

bool WindowsDeviceHome::command(int id) {
    if (id == refreshCommand) { refresh_addresses(); return true; }
    const bool shortcut = id == quickSendCommand || id == quickReceiveCommand;
    if (id == quickSendCommand) id = sendCommand;
    if (id == quickReceiveCommand) id = receiveCommand;
    if ((id < devicesCommand || id > helpCommand) && id != settingsCommand) return false;
    page_ = id == settingsCommand ? WindowsHomePage::settings
                                 : static_cast<WindowsHomePage>(id - devicesCommand);
    if (page_ != WindowsHomePage::receive) SetWindowTextW(addresses_, L"");
    layout();
    refresh_addresses();
    update_summary();
    if (shortcut) SetFocus(page_ == WindowsHomePage::send
        ? GetDlgItem(sendPanel_, WindowsSourceView::endpointControl) : addresses_);
    RedrawWindow(window_, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN);
    return true;
}

void WindowsDeviceHome::update_summary() {
    if (!window_) return;
    SetWindowTextW(summary_, summary_text());
    InvalidateRect(window_, nullptr, FALSE);
}

void WindowsDeviceHome::update_stop() {
    if (!stopCurrent_) return;
    const bool stopping = source_ == WindowsSourceRuntimeState::stopping;
    const bool sending = sourcePending_ || source_ != WindowsSourceRuntimeState::idle;
    const bool receiving = windows_receiver_session_in_progress(receiver_);
    SetWindowTextW(stopCurrent_, stopping ? L"正在停止…" : sending ? L"停止投出"
        : receiving ? L"停止接收" : L"停止当前会话");
    EnableWindow(stopCurrent_, !stopping && (sending || receiving));
    InvalidateRect(stopCurrent_, nullptr, FALSE);
}

void WindowsDeviceHome::refresh(const ReceiverPresentationSnapshot& receiver,
    WindowsSourceRuntimeState source, bool sourcePending) {
    const bool readinessChanged = receiver_.listenerReady != receiver.listenerReady
        || source_ != source || sourcePending_ != sourcePending;
    const bool changed = readinessChanged || receiver_.phase != receiver.phase
        || receiver_.shows_video() != receiver.shows_video();
    receiver_ = receiver;
    source_ = source;
    sourcePending_ = sourcePending;
    if (changed) { update_summary(); update_stop(); }
    if (readinessChanged) refresh_addresses();
}

bool WindowsDeviceHome::control_color(UINT message, HDC dc, HWND control, LRESULT& result) const {
    if (!window_ || !dc || (message != WM_CTLCOLORSTATIC && message != WM_CTLCOLORBTN
        && message != WM_CTLCOLOREDIT && message != WM_CTLCOLORLISTBOX)) return false;
    const bool caption = control == summary_;
    SetTextColor(dc, caption ? colors_.secondary : colors_.text);
    SetBkColor(dc, caption ? colors_.canvas : colors_.surface);
    result = reinterpret_cast<LRESULT>(caption ? canvas_ : surface_);
    return true;
}

bool WindowsDeviceHome::draw_button(const DRAWITEMSTRUCT& item) const {
    if (item.CtlType != ODT_BUTTON || !item.hDC) return false;
    const auto id = static_cast<int>(item.CtlID);
    const bool sourceButton = id == WindowsSourceView::shareControl || id == WindowsSourceView::stopControl;
    const bool stopCurrent = id == stopCurrentCommand;
    if (!sourceButton && !stopCurrent && id != settingsCommand && id != forgetAllCommand
        && (id < devicesCommand || id > refreshCommand)) return false;
    const bool nav = (id >= devicesCommand && id <= helpCommand) || id == settingsCommand;
    const int navIndex = id == settingsCommand ? 4 : id - devicesCommand;
    const bool active = nav && navIndex == static_cast<int>(page_);
    const bool shortcut = id == quickSendCommand || id == quickReceiveCommand;
    const bool pressed = item.itemState & ODS_SELECTED;
    const bool disabled = item.itemState & ODS_DISABLED;
    const bool primary = !disabled && (sourceButton || stopCurrent);
    const auto s = [this](int value) { return MulDiv(value, dpi_, 96); };
    const auto dc = item.hDC;
    const auto area = item.rcItem;
    const auto bg = nav || stopCurrent ? colors_.sidebar : sourceButton ? colors_.surface : colors_.canvas;
    const auto face = pressed ? colors_.selected : primary ? colors_.accent
        : nav && !active ? bg : colors_.surface;
    const auto fg = primary && !pressed ? colors_.onAccent : disabled ? colors_.secondary
        : active || pressed ? colors_.accent : colors_.text;
    const int saved = SaveDC(dc);
    box(dc, area, bg, bg, 0);
    box(dc, area, face, nav || primary ? face : colors_.outline, s(shortcut ? 30 : 18));
    wchar_t label[128]{};
    GetWindowTextW(item.hwndItem, label, static_cast<int>(std::size(label)));
    if (nav) {
        constexpr const wchar_t* icons[]{L"\uE772", L"\uE74A", L"\uE896", L"\uE897", L"\uE713"};
        text(dc, icon_, {s(12), 0, s(48), area.bottom}, icons[navIndex], fg, centered);
        text(dc, body_, {s(56), 0, area.right - s(8), area.bottom}, label, fg, row);
        if (active) box(dc, {s(1), s(12), s(5), area.bottom - s(12)}, colors_.accent, colors_.accent, s(4));
    } else if (shortcut) {
        const auto right = area.right - s(18);
        const bool send = id == quickSendCommand;
        const RECT symbol{s(20), s(20), s(66), s(66)};
        box(dc, symbol, colors_.selected, colors_.selected, s(20));
        text(dc, icon_, symbol, send ? L"\uE74A" : L"\uE896", colors_.accent, centered);
        text(dc, icon_, {right - s(32),s(20),right,s(66)}, L"\uE72A", colors_.secondary, centered);
        text(dc, heading_, {s(20),s(76),right,s(113)}, label, colors_.text, row);
        text(dc, body_, {s(20),s(120),right,s(190)}, send
            ? L"将此电脑的画面共享到另一台设备。"
            : L"查看本机地址，在独立窗口接收投屏。", colors_.secondary);
    } else {
        text(dc, body_, area, label, fg, centered);
    }
    if ((item.itemState & ODS_FOCUS) && !(item.itemState & ODS_NOFOCUSRECT)) {
        auto focus = area;
        InflateRect(&focus, -s(5), -s(5));
        DrawFocusRect(dc, &focus);
    }
    RestoreDC(dc, saved);
    return true;
}

const wchar_t* WindowsDeviceHome::summary_text() const noexcept {
    if (sourcePending_ && source_ == WindowsSourceRuntimeState::idle) return L"正在准备投出本机，可随时停止。";
    if (source_ != WindowsSourceRuntimeState::idle) return windows_source_state_text(source_);
    if (receiver_.phase == ReceiverPhase::authenticating) return L"正在验证连接，请核对对方设备。";
    if (receiver_.phase == ReceiverPhase::awaitingApproval) return L"收到连接请求，请在配对提示中核对设备。";
    if (receiver_.phase == ReceiverPhase::preparingMedia || receiver_.phase == ReceiverPhase::awaitingAnchor)
        return L"设备已连接，正在等待画面。";
    if (receiver_.phase == ReceiverPhase::recovering && receiver_.generation == 0)
        return receiver_.listenerReady ? L"部分接收地址正在更新，仍可从其他地址连接。"
                                       : L"接收服务暂未就绪，正在重试。";
    if (receiver_.phase == ReceiverPhase::recovering) return L"接收画面中断，正在恢复。可随时停止接收。";
    if (receiver_.phase == ReceiverPhase::degraded) return L"正在接收画面，传输暂不流畅。可查看镜像窗口或停止接收。";
    if (receiver_.shows_video()) return L"正在接收画面，可在独立镜像窗口中查看。";
    if (page_ == WindowsHomePage::send) return windows_source_state_text(source_);
    return receiver_.listenerReady ? L"接收已就绪，等待其他设备连接。"
                                   : L"接收暂未就绪，请查看连接帮助。";
}

void WindowsDeviceHome::paint(HDC dc) {
    if (!window_ || !dc || !canvas_) return;
    RECT client{};
    GetClientRect(window_, &client);
    const auto s = [this](int value) { return MulDiv(value, dpi_, 96); };
    const bool compact = client.bottom < s(480);
    const int saved = SaveDC(dc);
    FillRect(dc, &client, canvas_);
    const RECT side{0, 0, s(192), client.bottom};
    box(dc, side, colors_.sidebar, colors_.sidebar, 0);
    const auto& product = windows_product_composition();
    if (product.internalTest) {
        text(dc, body_, {s(18),s(20),s(182),s(102)}, product.productName, colors_.accent);
    } else {
        box(dc, {s(20),s(43),s(44),s(62)}, colors_.sidebar, colors_.accent, s(8));
        box(dc, {s(28),s(36),s(52),s(55)}, colors_.accent, colors_.accent, s(8));
        text(dc, body_, {s(62),s(25),s(187),s(75)}, product.productName, colors_.text, row);
    }
    const auto left = s(228);
    const auto right = client.right - s(36);
    const wchar_t* headings[]{L"连接设备", L"投出本机", L"接收画面", L"连接帮助", L"设置"};
    text(dc, title_, {left,s(26),right,s(80)}, headings[static_cast<int>(page_)], colors_.text, row);
    if (page_ == WindowsHomePage::devices) {
        text(dc, body_, {left,s(448),right,client.bottom - s(12)},
            L"两台设备请连接同一可信网络。首次配对时，请核对设备名称。", colors_.secondary);
    } else if (page_ == WindowsHomePage::send) {
        box(dc, {left,s(150),right,s(472)}, colors_.surface, colors_.outline, s(30));
    } else if (page_ == WindowsHomePage::receive) {
        box(dc, {left,s(150),right,s(346)}, colors_.surface, colors_.outline, s(30));
        const auto& runtime = windows_product_runtime_composition();
        text(dc, body_, {left+s(20),s(166),right-s(20),s(199)},
            runtime.receiverLoopbackOnly ? L"Windows-Linux 开发接收地址（仅本机）"
                                         : L"在发送设备上输入本机地址", colors_.secondary, row);
        text(dc, body_, {left+s(20),s(298),right-s(20),s(338)},
            runtime.receiverLoopbackOnly ? L"Linux 首次连接时，请核对测试设备名称。"
                                         : L"有多个地址时，请选择与发送设备处于同一网络的地址。", colors_.secondary);
        text(dc, body_, {left,s(448),right,client.bottom-s(12)},
            L"默认仅查看。控制需要对端授权，并在镜像窗口中单独开启。", colors_.secondary);
    } else if (page_ == WindowsHomePage::settings) {
        box(dc, {left,s(150),right,s(400)}, colors_.surface, colors_.outline, s(30));
        text(dc, heading_, {left+s(20),s(168),right-s(20),s(205)},
             L"配对与隐私", colors_.text, row);
        text(dc, body_, {left+s(20),s(214),right-s(20),s(316)},
             L"配对后，设备可使用本机保存的凭据再次连接。撤销信任会停止当前会话、移除本机所有配对记录并退出。",
             colors_.secondary);
        if (!compact) text(dc, body_, {left,s(424),right,client.bottom-s(12)},
            L"重新连接时需要再次配对。若对方仍保留旧记录，请同时在对方设备上移除配对。",
            colors_.secondary);
    } else {
        const auto section = [&](int top, const wchar_t* title, const wchar_t* detail) {
            text(dc, heading_, {left,s(top),right,s(top+35)}, title, colors_.text, row);
            text(dc, body_, {left,s(top+42),right,s(top+118)}, detail, colors_.secondary);
        };
        section(142, L"找不到接收设备",
            L"请将两台设备连接到同一可信网络。在接收端打开“接收画面”，刷新地址后重新输入。");
        section(262, L"连接被阻止",
            windows_product_runtime_composition().receiverLoopbackOnly
            ? L"请确认 WSL 能访问本机回环地址。Windows 接收端口为 8890，Linux 接收端口为 8891。"
            : L"在 Windows 防火墙中仅允许 Superconnect 使用可信的专用网络。确认接收端的 TCP 8888 端口可用。");
        section(382, L"退出或切换方向",
            L"F11 切换全屏，Esc 返回窗口，右 Alt 释放输入。切换投屏方向前先停止当前共享。");
    }
    RestoreDC(dc, saved);
}
} // namespace superconnect
#endif
