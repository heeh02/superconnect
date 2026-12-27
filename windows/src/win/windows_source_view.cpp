#include "win/windows_discovery_window.hpp"
#include "win/windows_source_view.hpp"
#include "win/windows_source_endpoint_text.hpp"
#include "product/windows_product_composition.hpp"
#include "win/windows_product_copy.hpp"
#include "win/windows_theme_tokens.generated.hpp"

#ifdef _WIN32

#include <algorithm>
#include <string_view>
#include <utility>

namespace superconnect {
namespace {

constexpr std::size_t kMaximumEndpointCharacters = 263;

std::string utf8(std::wstring_view value) {
    if (value.empty()) return {};
    const int size = WideCharToMultiByte(
        CP_UTF8, WC_ERR_INVALID_CHARS, value.data(), static_cast<int>(value.size()),
        nullptr, 0, nullptr, nullptr);
    if (size <= 0) return {};
    std::string result(static_cast<std::size_t>(size), '\0');
    if (WideCharToMultiByte(
            CP_UTF8, WC_ERR_INVALID_CHARS, value.data(), static_cast<int>(value.size()),
            result.data(), size, nullptr, nullptr) != size) return {};
    return result;
}

std::wstring window_text(HWND window) {
    if (window == nullptr) return {};
    const int length = GetWindowTextLengthW(window);
    if (length <= 0 || static_cast<std::size_t>(length) > kMaximumEndpointCharacters) return {};
    std::wstring value(static_cast<std::size_t>(length) + 1, L'\0');
    if (GetWindowTextW(window, value.data(), length + 1) <= 0) return {};
    value.resize(static_cast<std::size_t>(length));
    return value;
}

std::optional<WindowsSourceEndpoint> parse_endpoint(std::wstring_view value) {
    if (value.empty() || value.size() > kMaximumEndpointCharacters) return std::nullopt;
    const auto parsed = parse_windows_source_endpoint_text(utf8(value));
    if (!parsed) return std::nullopt;
    WindowsSourceEndpoint endpoint{parsed->host, parsed->port};
    return endpoint.valid() ? std::optional<WindowsSourceEndpoint>(std::move(endpoint))
                            : std::nullopt;
}

} // namespace

const wchar_t* windows_source_state_text(WindowsSourceRuntimeState state) noexcept {
    switch (state) {
    case WindowsSourceRuntimeState::idle: return L"选择接收设备地址和要投出的显示器，开始共享画面。";
    case WindowsSourceRuntimeState::selecting: return L"选择接收设备地址和要投出的显示器，开始共享画面。";
    case WindowsSourceRuntimeState::connecting: return L"正在连接设备";
    case WindowsSourceRuntimeState::authenticating: return L"请查看对端配对提示，正在验证连接";
    case WindowsSourceRuntimeState::ready: return L"正在开始投屏";
    case WindowsSourceRuntimeState::streaming: return L"正在投屏 · 仅查看";
    case WindowsSourceRuntimeState::recovering: return L"连接中断，正在重连";
    case WindowsSourceRuntimeState::stopping: return L"正在停止…";
    case WindowsSourceRuntimeState::terminal: return L"本次操作未完成 · 停止后可重试";
    }
    return L"本次操作未完成";
}

namespace {

HWND create_child(
    LPCWSTR className,
    LPCWSTR text,
    DWORD style,
    HWND parent,
    int controlId,
    DWORD extendedStyle = 0
) {
    return CreateWindowExW(
        extendedStyle, className, text, style, 0, 0, 0, 0, parent,
        controlId == 0 ? nullptr : reinterpret_cast<HMENU>(static_cast<INT_PTR>(controlId)),
        GetModuleHandleW(nullptr), nullptr);
}

}  // namespace

WindowsSourceView::WindowsSourceView() = default;
WindowsSourceView::~WindowsSourceView() = default;

bool WindowsSourceView::create_controls(HWND parent, ShareHandler share, StopHandler stop) {
    if (parent == nullptr || endpointEdit_ != nullptr) return false;
    parent_ = parent;
    shareHandler_ = std::move(share);
    stopHandler_ = std::move(stop);

    const auto& runtime = windows_product_runtime_composition();
    const wchar_t* endpointLabel = runtime.profile
            == WindowsRuntimeProfile::windowsLinuxDevelopmentInternal
        ? L"Linux 接收地址（例如 127.0.0.1:8891）"
        : L"接收设备地址（端口可选，默认 8888）";
    endpointLabel_ = create_child(
        L"STATIC", endpointLabel, WS_CHILD | WS_VISIBLE, parent, 0);
    endpointEdit_ = create_child(
        L"EDIT", L"", WS_CHILD | WS_VISIBLE | WS_TABSTOP | ES_AUTOHSCROLL,
        parent, endpointControl, WS_EX_CLIENTEDGE);
    if (runtime.profile == WindowsRuntimeProfile::standard && !runtime.receiverLoopbackOnly) {
        discoveryButton_ = create_child(L"BUTTON", L"查找设备",
            WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_PUSHBUTTON, parent, discoveryControl);
        if (!discoveryButton_) { destroy_controls(); return false; }
    }
    monitorLabel_ = create_child(L"STATIC", L"共享的显示器 · 仅查看", WS_CHILD | WS_VISIBLE, parent, 0);
    monitorCombo_ = create_child(
        L"COMBOBOX", nullptr,
        WS_CHILD | WS_VISIBLE | WS_TABSTOP | CBS_DROPDOWNLIST | WS_VSCROLL,
        parent, monitorControl);
    shareButton_ = create_child(
        L"BUTTON", windows_product_copy(receiver_display::copyKeyConnect), WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW,
        parent, shareControl);
    stopButton_ = create_child(
        L"BUTTON", windows_product_copy(receiver_display::copyKeyStop), WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_OWNERDRAW,
        parent, stopControl);
    statusStatic_ = create_child(
        L"STATIC", windows_source_state_text(WindowsSourceRuntimeState::idle), WS_CHILD | WS_VISIBLE | SS_LEFT,
        parent, statusControl);
    if (!endpointLabel_ || !endpointEdit_ || !monitorLabel_ || !monitorCombo_
        || !shareButton_ || !stopButton_ || !statusStatic_) {
        destroy_controls();
        return false;
    }
    SendMessageW(endpointEdit_, EM_SETLIMITTEXT, kMaximumEndpointCharacters, 0);

    static_cast<void>(refresh_monitors());
    if (!monitors_.empty()) {
        displayChanged_ = SendMessageW(monitorCombo_, CB_SETCURSEL, 0, 0) == CB_ERR;
    }
    layout_controls();
    if (receiverFullscreen_) set_receiver_fullscreen(true);
    return true;
}

bool WindowsSourceView::refresh_monitors() {
    return update_monitors(enumerate_monitors());
}

bool WindowsSourceView::update_monitors(std::vector<WindowsSourceMonitorOption> monitors) {
    if (!monitorCombo_) return false;
    const auto previous = selected_monitor();
    if (previous && monitors == monitors_) return true;
    monitors_ = std::move(monitors);
    SendMessageW(monitorCombo_, CB_RESETCONTENT, 0, 0);
    bool restored = false;
    for (std::size_t index = 0; index < monitors_.size(); ++index) {
        const auto& option = monitors_[index];
        std::wstring label = L"显示器" + std::to_wstring(index + 1) + L" · ";
        label.append(std::to_wstring(option.width));
        label.append(L"×");
        label.append(std::to_wstring(option.height));
        const auto item = SendMessageW(
            monitorCombo_, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(label.c_str()));
        if (item >= 0) {
            SendMessageW(
                monitorCombo_, CB_SETITEMDATA, static_cast<WPARAM>(item),
                static_cast<LPARAM>(index));
            if (previous && option == *previous && !restored) {
                restored = SendMessageW(monitorCombo_, CB_SETCURSEL, item, 0) != CB_ERR;
            }
        }
    }
    displayChanged_ = !restored;
    return restored;
}

void WindowsSourceView::destroy_controls() noexcept {
    discovery_.reset();
    const HWND controls[] = {
        endpointLabel_, endpointEdit_, discoveryButton_, monitorLabel_, monitorCombo_,
        shareButton_, stopButton_, statusStatic_,
    };
    for (const auto control : controls) {
        if (control != nullptr) DestroyWindow(control);
    }
    endpointLabel_ = nullptr;
    endpointEdit_ = nullptr;
    discoveryButton_ = nullptr;
    lookupFailed_ = false;
    monitorLabel_ = nullptr;
    monitorCombo_ = nullptr;
    shareButton_ = nullptr;
    stopButton_ = nullptr;
    statusStatic_ = nullptr;
    parent_ = nullptr;
    monitors_.clear();
    shareHandler_ = {};
    stopHandler_ = {};
}

void WindowsSourceView::layout_controls() {
    if (parent_ == nullptr || endpointEdit_ == nullptr || monitorCombo_ == nullptr) return;
    RECT bounds{};
    GetClientRect(parent_, &bounds);
    const int clientWidth = static_cast<int>(bounds.right - bounds.left);
    const int dpi = GetDpiForWindow(parent_);
    const auto s = [dpi](int value) { return MulDiv(value, dpi, 96); };
    const int margin = s(24);
    const int fieldWidth = std::max(1, clientWidth - margin * 2);
    MoveWindow(endpointLabel_, margin, s(12), fieldWidth, s(26), TRUE);
    const int lookupWidth = discoveryButton_ ? std::min(s(116), fieldWidth / 3) : 0;
    const int editWidth = fieldWidth - (lookupWidth ? lookupWidth + s(theme::gap) : 0);
    MoveWindow(endpointEdit_, margin, s(42), std::max(1, editWidth), s(34), TRUE);
    if (discoveryButton_) {
        MoveWindow(discoveryButton_, margin + fieldWidth - lookupWidth, s(37), lookupWidth, s(44), TRUE);
        if (discovery_ && !IsWindowVisible(parent_)) discovery_->close();
    }
    SendMessageW(endpointEdit_, EM_SETMARGINS, EC_LEFTMARGIN | EC_RIGHTMARGIN,
                 MAKELPARAM(s(8), s(8)));
    SendMessageW(monitorCombo_, CB_SETITEMHEIGHT, static_cast<WPARAM>(-1), s(28));
    MoveWindow(monitorLabel_, margin, s(92), fieldWidth, s(26), TRUE);
    MoveWindow(monitorCombo_, margin, s(122), fieldWidth, s(180), TRUE);
    const int buttonWidth = std::max(1, (fieldWidth - s(16)) / 2);
    MoveWindow(shareButton_, margin, s(180), buttonWidth, s(theme::controlMinHeight), TRUE);
    MoveWindow(stopButton_, margin + buttonWidth + s(16), s(180), buttonWidth, s(theme::controlMinHeight), TRUE);
    MoveWindow(statusStatic_, margin, s(238), fieldWidth, s(44), TRUE);
}

void WindowsSourceView::update_controls(
    const WindowsSourceRuntimeSnapshot& snapshot,
    bool waitingReceiverStopped
) {
    if (shareButton_ == nullptr) return;
    const bool idle = snapshot.state == WindowsSourceRuntimeState::idle;
    const bool canEdit = idle && !waitingReceiverStopped;
    const auto selected = selected_monitor();
    const bool canShare = canEdit && !displayChanged_ && selected && selected->supported();
    EnableWindow(shareButton_, canShare ? TRUE : FALSE);
    EnableWindow(endpointEdit_, canEdit ? TRUE : FALSE);
    if (discoveryButton_) EnableWindow(discoveryButton_, canEdit ? TRUE : FALSE);
    if (!canEdit && discovery_) discovery_->close();
    EnableWindow(monitorCombo_, canEdit && !monitors_.empty() ? TRUE : FALSE);
    EnableWindow(
        stopButton_, (waitingReceiverStopped || !idle) ? TRUE : FALSE);

    if (displayChanged_) {
        SetWindowTextW(statusStatic_, monitors_.empty()
            ? L"未检测到显示器，请连接后重试" : L"显示设置已更改，请重新选择显示器");
    } else if (selected && !selected->supported()) {
        SetWindowTextW(statusStatic_, L"此显示模式无法投屏。请选择其他显示器，或将分辨率的宽和高调为偶数。");
    } else if (invalidEndpoint_) {
        SetWindowTextW(statusStatic_, windows_product_copy(receiver_display::copyKeyInvalidAddress));
    } else if (waitingReceiverStopped) {
        SetWindowTextW(statusStatic_, L"正在停止接收，随后开始投出本机");
    } else if (idle && lookupFailed_) {
        SetWindowTextW(statusStatic_, L"暂时无法查找设备。请手动输入接收地址。");
    } else if (idle) {
        SetWindowTextW(statusStatic_, L"将共享整个屏幕。请先关闭私人内容，锁屏或休眠会停止投屏。");
    } else {
        SetWindowTextW(statusStatic_, windows_source_state_text(snapshot.state));
    }
}

void WindowsSourceView::set_receiver_fullscreen(bool fullscreen) {
    receiverFullscreen_ = fullscreen;
    if (fullscreen && discovery_) discovery_->close();
    const int visibility = fullscreen ? SW_HIDE : SW_SHOW;
    const HWND controls[] = {
        endpointLabel_, endpointEdit_, discoveryButton_, monitorLabel_, monitorCombo_,
        shareButton_, stopButton_, statusStatic_,
    };
    for (const auto control : controls) {
        if (control != nullptr) ShowWindow(control, visibility);
    }
}

bool WindowsSourceView::handle_command(WPARAM wParam) {
    if (LOWORD(wParam) == endpointControl && HIWORD(wParam) == EN_CHANGE) {
        invalidEndpoint_ = false;
        lookupFailed_ = false;
        if (discovery_) discovery_->close();
    }
    if (LOWORD(wParam) == monitorControl && HIWORD(wParam) == CBN_SELCHANGE) {
        displayChanged_ = !selected_monitor().has_value();
        return true;
    }
    if (HIWORD(wParam) != BN_CLICKED) return false;
    switch (LOWORD(wParam)) {
    case discoveryControl: {
        if (!discoveryButton_ || !IsWindowEnabled(discoveryButton_)
            || !IsWindowVisible(discoveryButton_) || !IsWindowEnabled(endpointEdit_)) return true;
        lookupFailed_ = false;
        try {
            if (!discovery_) discovery_ = std::make_unique<WindowsDiscoveryWindow>();
            if (discovery_->open(endpointEdit_)) return true;
        } catch (...) {
            discovery_.reset();
        }
        lookupFailed_ = true;
        return true;
    }
    case shareControl: {
        if (discovery_) discovery_->close();
        if (!refresh_monitors()) {
            SetFocus(monitorCombo_);
            return true;
        }
        const auto selected = selected_monitor();
        if (!selected || !selected->supported()) {
            SetFocus(monitorCombo_);
            return true;
        }
        const auto intent = selected_intent();
        if (!intent || !shareHandler_) {
            invalidEndpoint_ = true;
            SetWindowTextW(statusStatic_, windows_product_copy(receiver_display::copyKeyInvalidAddress));
            SetFocus(endpointEdit_);
            SendMessageW(endpointEdit_, EM_SETSEL, 0, -1);
            return true;
        }
        invalidEndpoint_ = false;
        shareHandler_(*intent);
        return true;
    }
    case stopControl:
        if (discovery_) discovery_->close();
        if (stopHandler_) stopHandler_();
        return true;
    default:
        return false;
    }
}

std::optional<WindowsSourceShareIntent> WindowsSourceView::selected_intent() const {
    if (endpointEdit_ == nullptr || monitorCombo_ == nullptr) return std::nullopt;
    const auto endpoint = parse_endpoint(window_text(endpointEdit_));
    const auto monitor = selected_monitor();
    if (!endpoint || !monitor || !monitor->supported()) return std::nullopt;
    return WindowsSourceShareIntent{*endpoint, *monitor};
}

std::optional<WindowsSourceMonitorOption> WindowsSourceView::selected_monitor() const {
    if (!monitorCombo_) return std::nullopt;
    const auto selected = SendMessageW(monitorCombo_, CB_GETCURSEL, 0, 0);
    if (selected == CB_ERR) return std::nullopt;
    const auto itemData = SendMessageW(
        monitorCombo_, CB_GETITEMDATA, static_cast<WPARAM>(selected), 0);
    if (itemData == CB_ERR || static_cast<std::size_t>(itemData) >= monitors_.size()) {
        return std::nullopt;
    }
    return monitors_[static_cast<std::size_t>(itemData)];
}

}  // namespace superconnect

#endif
