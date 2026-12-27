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
constexpr LPARAM kPickedTarget = -2;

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
    case WindowsSourceRuntimeState::idle: return L"选择接收设备地址和要投出的窗口或屏幕。";
    case WindowsSourceRuntimeState::selecting: return L"选择接收设备地址和要投出的窗口或屏幕。";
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
    monitorLabel_ = create_child(L"STATIC", L"共享内容 · 仅查看", WS_CHILD | WS_VISIBLE, parent, 0);
    monitorCombo_ = create_child(
        L"COMBOBOX", nullptr,
        WS_CHILD | WS_VISIBLE | WS_TABSTOP | CBS_DROPDOWNLIST | WS_VSCROLL,
        parent, monitorControl);
    pickerButton_ = create_child(
        L"BUTTON", L"选择窗口或屏幕…", WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_PUSHBUTTON,
        parent, pickerControl);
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
        || !pickerButton_ || !shareButton_ || !stopButton_ || !statusStatic_) {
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

void WindowsSourceView::cancel_picker() noexcept {
    pickerFailed_ = false;
    pickerClosed_ = false;
    if (!picker_) return;
    picker_->retire();
    picker_.reset();
    if (!monitorCombo_) return;
    const auto last = SendMessageW(monitorCombo_, CB_GETCOUNT, 0, 0) - 1;
    if (last >= 0 && SendMessageW(monitorCombo_, CB_GETITEMDATA, last, 0) == kPickedTarget) {
        const bool current = SendMessageW(monitorCombo_, CB_GETCURSEL, 0, 0) == last;
        SendMessageW(monitorCombo_, CB_DELETESTRING, last, 0);
        if (current) SendMessageW(monitorCombo_, CB_SETCURSEL, static_cast<WPARAM>(-1), 0);
    }
    displayChanged_ = SendMessageW(monitorCombo_, CB_GETCURSEL, 0, 0) == CB_ERR;
}

void WindowsSourceView::begin_picker() {
    cancel_picker();
    // Clear the old target *before* entering system UI. Cancellation must
    // never leave an implicitly shareable monitor behind.
    SendMessageW(monitorCombo_, CB_SETCURSEL, static_cast<WPARAM>(-1), 0);
    invalidEndpoint_ = false;
    displayChanged_ = true;
    EnableWindow(shareButton_, FALSE);
    picker_ = WindowsSourcePicker::begin(
        GetAncestor(parent_, GA_ROOT), MAKEWPARAM(pickerWake, BN_CLICKED));
    pickerFailed_ = !picker_;
}

bool WindowsSourceView::has_picked_target() const {
    if (!picker_ || !monitorCombo_) return false;
    const auto selected = SendMessageW(monitorCombo_, CB_GETCURSEL, 0, 0);
    return selected >= 0 && SendMessageW(monitorCombo_, CB_GETITEMDATA, selected, 0) == kPickedTarget
        && picker_->available();
}

bool WindowsSourceView::show_picked_target() {
    if (!picker_ || !picker_->available()) return false;
    const auto label = picker_->label();
    const auto index = SendMessageW(
        monitorCombo_, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(label.c_str()));
    if (index < 0) return false;
    if (SendMessageW(monitorCombo_, CB_SETITEMDATA, index, kPickedTarget) == CB_ERR
        || SendMessageW(monitorCombo_, CB_SETCURSEL, index, 0) == CB_ERR) {
        SendMessageW(monitorCombo_, CB_DELETESTRING, index, 0);
        return false;
    }
    return true;
}

void WindowsSourceView::picker_changed() {
    if (!picker_) return;
    if (picker_->state() == WindowsPickState::closed) {
        cancel_picker();
        if (sourceBusy_ && stopHandler_) stopHandler_();
        pickerClosed_ = true;
    } else if (picker_->state() == WindowsPickState::selected && !has_picked_target()) {
        displayChanged_ = !show_picked_target();
        if (displayChanged_) {
            cancel_picker();
            pickerFailed_ = true;
        }
    }
}

bool WindowsSourceView::refresh_monitors() {
    return update_monitors(enumerate_monitors());
}

bool WindowsSourceView::update_monitors(std::vector<WindowsSourceMonitorOption> monitors) {
    if (!monitorCombo_) return false;
    const auto previous = selected_monitor();
    const bool hadPickedTarget = has_picked_target();
    if ((previous || hadPickedTarget) && monitors == monitors_) return true;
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
    if (hadPickedTarget) restored = show_picked_target();
    displayChanged_ = !restored;
    return restored;
}

void WindowsSourceView::destroy_controls() noexcept {
    cancel_picker();
    const HWND controls[] = {
        endpointLabel_, endpointEdit_, monitorLabel_, monitorCombo_, pickerButton_,
        shareButton_, stopButton_, statusStatic_,
    };
    for (const auto control : controls) {
        if (control != nullptr) DestroyWindow(control);
    }
    endpointLabel_ = nullptr;
    endpointEdit_ = nullptr;
    monitorLabel_ = nullptr;
    monitorCombo_ = nullptr;
    pickerButton_ = nullptr;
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
    MoveWindow(endpointEdit_, margin, s(42), fieldWidth, s(34), TRUE);
    SendMessageW(endpointEdit_, EM_SETMARGINS, EC_LEFTMARGIN | EC_RIGHTMARGIN,
                 MAKELPARAM(s(8), s(8)));
    SendMessageW(monitorCombo_, CB_SETITEMHEIGHT, static_cast<WPARAM>(-1), s(28));
    MoveWindow(monitorLabel_, margin, s(92), fieldWidth, s(26), TRUE);
    const int pickerWidth = std::min(s(176), (fieldWidth - s(8)) / 2);
    const int comboWidth = std::max(1, fieldWidth - pickerWidth - s(8));
    MoveWindow(monitorCombo_, margin, s(122), comboWidth, s(180), TRUE);
    MoveWindow(pickerButton_, margin + comboWidth + s(8), s(119),
               std::max(1, pickerWidth), s(40), TRUE);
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
    sourceBusy_ = waitingReceiverStopped || !idle;
    const auto selection = picker_ ? picker_->state() : WindowsPickState::retired;
    const bool choosing = selection == WindowsPickState::pending;
    const bool canEdit = idle && !waitingReceiverStopped && !choosing;
    const auto selected = selected_monitor();
    const bool picked = has_picked_target();
    const bool canShare = canEdit && !displayChanged_
        && (picked || (!picker_ && selected && selected->supported()));
    EnableWindow(shareButton_, canShare ? TRUE : FALSE);
    EnableWindow(endpointEdit_, canEdit ? TRUE : FALSE);
    EnableWindow(pickerButton_, canEdit ? TRUE : FALSE);
    EnableWindow(monitorCombo_, canEdit && !monitors_.empty() ? TRUE : FALSE);
    EnableWindow(
        stopButton_, (choosing || waitingReceiverStopped || !idle) ? TRUE : FALSE);

    if (choosing) {
        SetWindowTextW(statusStatic_, L"请在系统选择器中选择一个窗口或屏幕。选择后仍需点击连接。");
    } else if (waitingReceiverStopped) {
        SetWindowTextW(statusStatic_, L"正在停止接收，随后开始投出本机");
    } else if (!idle) {
        SetWindowTextW(statusStatic_, windows_source_state_text(snapshot.state));
    } else if (selection == WindowsPickState::cancelled) {
        SetWindowTextW(statusStatic_, L"已取消选择。请重新选择窗口或屏幕。");
    } else if (selection == WindowsPickState::unsupported) {
        SetWindowTextW(statusStatic_, L"所选内容的尺寸不受支持，请重新选择。");
    } else if (pickerClosed_ || selection == WindowsPickState::closed) {
        SetWindowTextW(statusStatic_, L"所选内容已关闭或尺寸发生变化，请重新选择。");
    } else if (pickerFailed_ || selection == WindowsPickState::unavailable) {
        SetWindowTextW(statusStatic_, L"无法打开系统选择器或读取目标，请检查系统录屏权限后重试。");
    } else if (displayChanged_) {
        SetWindowTextW(statusStatic_, monitors_.empty()
            ? L"未检测到显示器，请连接后重试" : L"显示设置已更改，请重新选择显示器");
    } else if (selected && !selected->supported()) {
        SetWindowTextW(statusStatic_, L"此显示模式无法投屏。请选择其他显示器，或将分辨率的宽和高调为偶数。");
    } else if (invalidEndpoint_) {
        SetWindowTextW(statusStatic_, windows_product_copy(receiver_display::copyKeyInvalidAddress));
    } else if (picked) {
        SetWindowTextW(statusStatic_, L"仅共享系统所选内容。关闭目标或调整窗口大小后需重新选择。");
    } else {
        SetWindowTextW(statusStatic_, L"将共享整个屏幕。请先关闭私人内容，锁屏或休眠会停止投屏。");
    }
}

void WindowsSourceView::set_receiver_fullscreen(bool fullscreen) {
    receiverFullscreen_ = fullscreen;
    const int visibility = fullscreen ? SW_HIDE : SW_SHOW;
    const HWND controls[] = {
        endpointLabel_, endpointEdit_, monitorLabel_, monitorCombo_, pickerButton_,
        shareButton_, stopButton_, statusStatic_,
    };
    for (const auto control : controls) {
        if (control != nullptr) ShowWindow(control, visibility);
    }
}

bool WindowsSourceView::handle_command(WPARAM wParam) {
    if (LOWORD(wParam) == endpointControl && HIWORD(wParam) == EN_CHANGE) invalidEndpoint_ = false;
    if (LOWORD(wParam) == monitorControl && HIWORD(wParam) == CBN_SELCHANGE) {
        if (selected_monitor()) cancel_picker();
        displayChanged_ = !selected_monitor() && !has_picked_target();
        return true;
    }
    if (HIWORD(wParam) != BN_CLICKED) return false;
    switch (LOWORD(wParam)) {
    case pickerControl:
        if (IsWindowEnabled(pickerButton_)) begin_picker();
        return true;
    case pickerWake:
        picker_changed();
        return true;
    case shareControl: {
        if (!IsWindowEnabled(shareButton_) || !refresh_monitors()) {
            SetFocus(monitorCombo_);
            return true;
        }
        const auto selected = selected_monitor();
        if (!has_picked_target() && (!selected || !selected->supported())) {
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
        if (picker_ && !sourceBusy_) {
            cancel_picker();
            return true;
        }
        if (stopHandler_) stopHandler_();
        return true;
    default:
        return false;
    }
}

std::optional<WindowsSourceShareIntent> WindowsSourceView::selected_intent() const {
    if (endpointEdit_ == nullptr || monitorCombo_ == nullptr) return std::nullopt;
    const auto endpoint = parse_endpoint(window_text(endpointEdit_));
    if (!endpoint) return std::nullopt;
    if (has_picked_target()) {
        const auto size = picker_->size();
        return WindowsSourceShareIntent{*endpoint,
            {nullptr, size.encoded_width(), size.encoded_height(), DXGI_MODE_ROTATION_IDENTITY, {}},
            picker_};
    }
    if (picker_) return std::nullopt;
    const auto monitor = selected_monitor();
    if (!monitor || !monitor->supported()) return std::nullopt;
    return WindowsSourceShareIntent{*endpoint, *monitor, {}};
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
