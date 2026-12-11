#include "win/windows_activation_view.hpp"

#ifdef _WIN32

#include "win/windows_commercial_composition.hpp"
#include "win/windows_theme_tokens.generated.hpp"

#include <commctrl.h>
#include <algorithm>
#include <climits>
#include <cstddef>
#include <string>
#include <string_view>

namespace superconnect {
namespace {

COLORREF color_ref(std::uint32_t rgb) noexcept {
    return RGB((rgb >> 16U) & 0xFFU, (rgb >> 8U) & 0xFFU, rgb & 0xFFU);
}

void draw_text(HDC dc, const wchar_t* text, RECT area, COLORREF color, HFONT font, UINT format) {
    const auto previous = SelectObject(dc, font);
    SetTextColor(dc, color);
    SetBkMode(dc, TRANSPARENT);
    DrawTextW(dc, text, -1, &area, format | DT_NOPREFIX);
    SelectObject(dc, previous);
}

int scaled(int value, unsigned dpi) noexcept {
    return static_cast<int>((static_cast<unsigned long long>(value)
                             * std::max(dpi, 96U)) / 96U);
}

RECT activation_card(HWND window) noexcept {
    RECT bounds{};
    GetClientRect(window, &bounds);
    const int width = std::max<LONG>(1, bounds.right - bounds.left);
    const int height = std::max<LONG>(1, bounds.bottom - bounds.top);
    const int cardWidth = std::max(1, std::min(width - 64, 760));
    const int cardHeight = std::max(1, std::min(height - 64, 420));
    return {
        (width - cardWidth) / 2,
        (height - cardHeight) / 2,
        (width + cardWidth) / 2,
        (height + cardHeight) / 2,
    };
}

std::optional<std::wstring> read_control_text(HWND control, int maximumCharacters) {
    if (control == nullptr) return std::nullopt;
    const int length = GetWindowTextLengthW(control);
    if (length < 0 || length > maximumCharacters) return std::nullopt;
    std::wstring value(static_cast<std::size_t>(length) + 1, L'\0');
    if (length != 0 && GetWindowTextW(control, value.data(), length + 1) <= 0) {
        return std::nullopt;
    }
    value.resize(static_cast<std::size_t>(length));
    return value;
}

std::optional<std::string> utf8(std::wstring_view value) {
    if (value.empty() || value.size() > static_cast<std::size_t>(INT_MAX)) return std::nullopt;
    const int length = WideCharToMultiByte(
        CP_UTF8, WC_ERR_INVALID_CHARS, value.data(), static_cast<int>(value.size()),
        nullptr, 0, nullptr, nullptr);
    if (length <= 0) return std::nullopt;
    std::string result(static_cast<std::size_t>(length), '\0');
    if (WideCharToMultiByte(
            CP_UTF8, WC_ERR_INVALID_CHARS, value.data(), static_cast<int>(value.size()),
            result.data(), length, nullptr, nullptr) != length) return std::nullopt;
    return result;
}

void wipe_wide(std::wstring& value) noexcept {
    if (!value.empty()) {
        auto* bytes = reinterpret_cast<volatile wchar_t*>(value.data());
        for (std::size_t index = 0; index < value.size(); ++index) bytes[index] = L'\0';
    }
    value.clear();
}

void wipe_text(std::string& value) noexcept {
    if (!value.empty()) {
        auto* bytes = reinterpret_cast<volatile unsigned char*>(value.data());
        for (std::size_t index = 0; index < value.size(); ++index) bytes[index] = 0;
    }
    value.clear();
}

}  // namespace

void WindowsActivationView::create_controls(HWND window) {
    const auto instance = GetModuleHandleW(nullptr);
    emailEdit_ = CreateWindowExW(
        WS_EX_CLIENTEDGE, L"EDIT", L"", WS_CHILD | WS_TABSTOP | ES_AUTOHSCROLL,
        0, 0, 0, 0, window, nullptr, instance, nullptr);
    codeEdit_ = CreateWindowExW(
        WS_EX_CLIENTEDGE, L"EDIT", L"", WS_CHILD | WS_TABSTOP | ES_NUMBER | ES_AUTOHSCROLL,
        0, 0, 0, 0, window, nullptr, instance, nullptr);
    requestButton_ = CreateWindowExW(
        0, L"BUTTON", L"Request code", WS_CHILD | WS_TABSTOP | BS_PUSHBUTTON,
        0, 0, 0, 0, window, reinterpret_cast<HMENU>(requestEmailCodeControl), instance, nullptr);
    verifyButton_ = CreateWindowExW(
        0, L"BUTTON", L"Verify code", WS_CHILD | WS_TABSTOP | BS_PUSHBUTTON,
        0, 0, 0, 0, window, reinterpret_cast<HMENU>(verifyEmailCodeControl), instance, nullptr);
    checkoutButton_ = CreateWindowExW(
        0, L"BUTTON", L"Open checkout", WS_CHILD | WS_TABSTOP | BS_PUSHBUTTON,
        0, 0, 0, 0, window, reinterpret_cast<HMENU>(checkoutControl), instance, nullptr);
    restoreButton_ = CreateWindowExW(
        0, L"BUTTON", L"Restore purchase", WS_CHILD | WS_TABSTOP | BS_PUSHBUTTON,
        0, 0, 0, 0, window, reinterpret_cast<HMENU>(restorePurchaseControl), instance, nullptr);
    deleteAccountButton_ = CreateWindowExW(
        0, L"BUTTON", kWindowsAccountDeletionLabel,
        WS_CHILD | WS_TABSTOP | BS_PUSHBUTTON,
        0, 0, 0, 0, window, reinterpret_cast<HMENU>(deleteAccountControl), instance, nullptr);
    if (emailEdit_) {
        SendMessageW(emailEdit_, EM_SETLIMITTEXT, 320, 0);
        SendMessageW(emailEdit_, EM_SETCUEBANNER, TRUE, reinterpret_cast<LPARAM>(L"Account email"));
    }
    if (codeEdit_) {
        SendMessageW(codeEdit_, EM_SETLIMITTEXT, 6, 0);
        SendMessageW(codeEdit_, EM_SETCUEBANNER, TRUE, reinterpret_cast<LPARAM>(L"6-digit code"));
    }
    layout_controls(window);
}

void WindowsActivationView::destroy_controls() noexcept {
    for (HWND* control : {&emailEdit_, &codeEdit_, &requestButton_, &verifyButton_,
                          &checkoutButton_, &restoreButton_, &deleteAccountButton_}) {
        if (*control != nullptr) DestroyWindow(*control);
        *control = nullptr;
    }
}

void WindowsActivationView::hide_controls() const noexcept {
    for (HWND control : {emailEdit_, codeEdit_, requestButton_, verifyButton_,
                         checkoutButton_, restoreButton_, deleteAccountButton_}) {
        if (control != nullptr) ShowWindow(control, SW_HIDE);
    }
}

void WindowsActivationView::layout_controls(HWND window) const {
    if (emailEdit_ == nullptr) return;
    RECT card{}; GetClientRect(window, &card);
    const unsigned dpi = GetDpiForWindow(window);
    const int inset = scaled(32, dpi);
    const int rowHeight = scaled(28, dpi);
    const int gap = scaled(10, dpi);
    const int buttonHeight = scaled(30, dpi);
    const int contentWidth = card.right - card.left - inset * 2;
    const int requestWidth = scaled(140, dpi);
    const int emailWidth = std::max(1, contentWidth - requestWidth - gap);
    const int emailY = card.top + scaled(24, dpi);
    MoveWindow(emailEdit_, card.left + inset, emailY, emailWidth, rowHeight, TRUE);
    MoveWindow(
        requestButton_, card.right - inset - requestWidth, emailY,
        requestWidth, buttonHeight, TRUE);
    const int codeWidth = scaled(145, dpi);
    const int verifyWidth = scaled(130, dpi);
    const int codeY = emailY + rowHeight + gap;
    MoveWindow(codeEdit_, card.left + inset, codeY, codeWidth, rowHeight, TRUE);
    MoveWindow(
        verifyButton_, card.left + inset + codeWidth + gap, codeY,
        verifyWidth, buttonHeight, TRUE);

    const int actionY = card.bottom - scaled(54, dpi);
    const int actionGap = scaled(12, dpi);
    const int restoreWidth = scaled(170, dpi);
    const int checkoutWidth = scaled(150, dpi);
    MoveWindow(
        checkoutButton_, card.left + inset, actionY, checkoutWidth, buttonHeight, TRUE);
    MoveWindow(
        restoreButton_, card.left + inset + checkoutWidth + actionGap,
        actionY, restoreWidth, buttonHeight, TRUE);
    const int deleteWidth = scaled(190, dpi);
    RECT bounds{};
    GetClientRect(window, &bounds);
    MoveWindow(
        deleteAccountButton_, std::max<int>(0, bounds.right - inset - deleteWidth), inset,
        deleteWidth, buttonHeight, TRUE);
}

void WindowsActivationView::update_controls(
    HWND window,
    const EmailActivationSnapshot& activation,
    const WindowsCommercialAccessSnapshot& commercial,
    bool runtimeSelected,
    bool runtimeAvailable,
    bool managementRuntimeAvailable,
    bool sourceAuthorized,
    bool fullscreen
) const {
    const bool visible = !windows_gui_receiver_access_allowed(commercial);
    for (HWND control : {emailEdit_, codeEdit_, requestButton_, verifyButton_}) {
        if (control != nullptr) ShowWindow(control, visible && !runtimeSelected ? SW_SHOW : SW_HIDE);
    }
    if (checkoutButton_) ShowWindow(checkoutButton_, visible ? SW_SHOW : SW_HIDE);
    const bool restoreVisible = windows_restore_purchase_visible(!visible, runtimeSelected,
                                                                 sourceAuthorized, fullscreen);
    if (restoreButton_) ShowWindow(restoreButton_, restoreVisible ? SW_SHOW : SW_HIDE);
    if (restoreButton_ && runtimeSelected) EnableWindow(restoreButton_, runtimeAvailable ? TRUE : FALSE);
    layout_controls(window);
    const bool deleting = activation.state == EmailActivationState::deletingAccount;
    const bool accountVisible = !fullscreen && (runtimeSelected || activation.sessionPresent);
    if (deleteAccountButton_) {
        ShowWindow(deleteAccountButton_, accountVisible ? SW_SHOW : SW_HIDE);
        SetWindowTextW(
            deleteAccountButton_, runtimeSelected ? kWindowsAccountManagementLabel
                : deleting ? L"正在删除…" : kWindowsAccountDeletionLabel);
        const bool accountEnabled = runtimeSelected ? managementRuntimeAvailable
            : activation.state == EmailActivationState::accountAuthenticated
                || activation.state == EmailActivationState::authorized;
        EnableWindow(deleteAccountButton_, accountEnabled ? TRUE : FALSE);
    }
    if (!visible) return;
    const bool busy = activation.state == EmailActivationState::requestingEmailCode
        || activation.state == EmailActivationState::verifyingEmailCode
        || activation.state == EmailActivationState::verifyingPaymentOrRestore
        || activation.state == EmailActivationState::enrollingDevice
        || activation.state == EmailActivationState::refreshingGrant
        || deleting;
    if (requestButton_) EnableWindow(requestButton_, busy ? FALSE : TRUE);
    if (verifyButton_) EnableWindow(
        verifyButton_, activation.state == EmailActivationState::awaitingEmailCode);
    const bool actionEnabled = runtimeSelected
        ? runtimeAvailable && !busy
        : activation.state == EmailActivationState::accountAuthenticated;
    if (checkoutButton_) EnableWindow(checkoutButton_, actionEnabled ? TRUE : FALSE);
    if (restoreButton_ && !runtimeSelected) EnableWindow(restoreButton_, actionEnabled ? TRUE : FALSE);
}

std::optional<std::string> WindowsActivationView::email_value() const {
    auto value = read_control_text(emailEdit_, 320);
    if (!value) return std::nullopt;
    auto result = utf8(*value);
    wipe_wide(*value);
    return result;
}

std::optional<CodeBuffer> WindowsActivationView::code_value() {
    auto value = read_control_text(codeEdit_, 6);
    if (codeEdit_) SetWindowTextW(codeEdit_, L"");
    if (!value) return std::nullopt;
    auto result = utf8(*value);
    wipe_wide(*value);
    if (!result) return std::nullopt;
    auto code = CodeBuffer::from(*result);
    wipe_text(*result);
    return code;
}

bool WindowsActivationView::handle_commercial_command(
    HWND window,
    int control,
    WindowsCommercialComposition& commercial
) {
    if (control == requestEmailCodeControl) {
        if (const auto email = email_value()) {
            static_cast<void>(commercial.request_email_code(*email));
        }
    } else if (control == verifyEmailCodeControl) {
        if (auto code = code_value()) {
            static_cast<void>(commercial.verify_email_code(std::move(*code)));
        }
    } else if (control == checkoutControl) {
        static_cast<void>(commercial.open_checkout());
    } else if (control == restorePurchaseControl) {
        static_cast<void>(commercial.restore_existing_purchase());
    } else if (control == deleteAccountControl) {
        if (commercial.runtime_selected()) {
            static_cast<void>(commercial.manage_account());
        } else {
            const auto activation = commercial.activation().snapshot();
            const bool canDelete = activation.sessionPresent
                && (activation.state == EmailActivationState::accountAuthenticated
                    || activation.state == EmailActivationState::authorized);
            if (canDelete && MessageBoxW(
                    window,
                    kWindowsAccountDeletionConfirmation,
                    kWindowsAccountDeletionLabel,
                    MB_YESNO | MB_ICONWARNING | MB_DEFBUTTON2
                ) == IDYES) {
                static_cast<void>(commercial.delete_account());
            }
        }
    } else {
        return false;
    }
    return true;
}

void WindowsActivationView::paint(
    HWND window,
    HDC dc,
    const RECT& bounds,
    const EmailActivationSnapshot& activation,
    const WindowsCommercialAccessSnapshot& commercial
) const {
    const auto model = windows_activation_render_model(activation, commercial);
    const int width = std::max<LONG>(1, bounds.right - bounds.left);
    const int height = std::max<LONG>(1, bounds.bottom - bounds.top);
    const unsigned dpi = GetDpiForWindow(window);
    const auto font_for = [dpi](int size, int weight) {
        return CreateFontW(
            -MulDiv(size, static_cast<int>(dpi), 72), 0, 0, 0, weight,
            FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
            CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_DONTCARE,
            L"Segoe UI"
        );
    };
    const auto canvas = CreateSolidBrush(color_ref(theme::canvasRgb));
    FillRect(dc, &bounds, canvas);
    DeleteObject(canvas);

    const int cardWidth = std::min(width - 64, 760);
    const int cardHeight = std::min(height - 64, 420);
    const RECT card{
        (width - cardWidth) / 2,
        (height - cardHeight) / 2,
        (width + cardWidth) / 2,
        (height + cardHeight) / 2,
    };
    const auto brush = CreateSolidBrush(color_ref(theme::surfaceRgb));
    const auto pen = CreatePen(PS_SOLID, 1, color_ref(theme::outlineRgb));
    const auto previousBrush = SelectObject(dc, brush);
    const auto previousPen = SelectObject(dc, pen);
    RoundRect(dc, card.left, card.top, card.right, card.bottom, 22, 22);
    SelectObject(dc, previousPen);
    SelectObject(dc, previousBrush);
    DeleteObject(pen);
    DeleteObject(brush);

    const auto titleFont = font_for(theme::headingSize, FW_SEMIBOLD);
    const auto headlineFont = font_for(theme::titleSize, FW_SEMIBOLD);
    const auto bodyFont = font_for(theme::bodySize, FW_NORMAL);
    const auto smallFont = font_for(theme::smallSize, FW_MEDIUM);
    const RECT title{card.left + 32, card.top + 28, card.right - 32, card.top + 60};
    const RECT headline{card.left + 32, card.top + 96, card.right - 32, card.top + 156};
    const RECT detail{
        card.left + 32, card.top + 174, card.right - 32,
        card.bottom - (windows_gui_receiver_access_allowed(commercial) ? 112 : 206)
    };
    const RECT action{card.left + 32, card.bottom - 82, card.right - 32, card.bottom - 34};
    draw_text(dc, model.title, title, color_ref(theme::secondaryTextRgb), titleFont,
              DT_LEFT | DT_VCENTER | DT_SINGLELINE);
    draw_text(dc, model.headline, headline, color_ref(theme::primaryTextRgb), headlineFont,
              DT_LEFT | DT_VCENTER | DT_WORDBREAK);
    draw_text(dc, model.detail, detail, color_ref(theme::secondaryTextRgb), bodyFont,
              DT_LEFT | DT_TOP | DT_WORDBREAK);
    draw_text(dc, model.action, action, color_ref(theme::accentRgb), bodyFont,
              DT_CENTER | DT_VCENTER | DT_SINGLELINE);
    if (model.projection.wirelessEntryAvailable) {
        const RECT wireless{card.left + 32, card.bottom - 116, card.right - 32, card.bottom - 88};
        draw_text(dc, windows_wireless_setup_copy(model.projection.wirelessState), wireless,
                  color_ref(theme::tertiaryTextRgb), smallFont,
                  DT_CENTER | DT_VCENTER | DT_SINGLELINE);
    }
    DeleteObject(smallFont);
    DeleteObject(bodyFont);
    DeleteObject(headlineFont);
    DeleteObject(titleFont);
}

}  // namespace superconnect

#endif
