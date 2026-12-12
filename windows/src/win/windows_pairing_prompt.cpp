#include "win/windows_pairing_prompt.hpp"

#ifdef _WIN32
#include <algorithm>
#include <utility>

namespace superconnect {

bool WindowsPairingPrompt::ask(
    HWND owner, std::wstring text, const WindowsPairingWindow& window
) {
    using Clock = std::chrono::steady_clock;
    if (!owner || text.empty() || !window.valid()) return false;
    auto ticket = std::make_shared<Request>(Request{std::move(text), owner, std::nullopt});
    std::unique_lock lock(mutex_);
    if (request_) return false;
    request_ = ticket;
    if (!PostMessageW(owner, wakeMessage, 0, 0)) {
        request_.reset();
        return false;
    }
    while (!ticket->answer.has_value() && window.valid()) {
        const auto poll = Clock::now() + std::chrono::milliseconds(50);
        changed_.wait_until(lock, std::min(window.deadline, poll));
    }
    const bool accepted = ticket->answer.value_or(false) && window.valid();
    request_.reset();
    lock.unlock();
    PostMessageW(owner, wakeMessage, 0, 0);
    return accepted;
}

WindowsPairingPrompt::Ticket WindowsPairingPrompt::pending(HWND owner) {
    std::scoped_lock lock(mutex_);
    if (!request_ || request_->owner != owner || request_->answer.has_value()) return {};
    return request_;
}

void WindowsPairingPrompt::answer(const Ticket& ticket, bool allow) {
    std::scoped_lock lock(mutex_);
    if (!ticket || ticket != request_ || ticket->answer.has_value()) return;
    ticket->answer = allow;
    changed_.notify_one();
}

void WindowsPairingPrompt::dismiss() noexcept {
    {
        std::scoped_lock lock(mutex_);
        if (request_ && !request_->answer.has_value()) {
            request_->answer = false;
            changed_.notify_one();
        }
    }
    if (dialog_) DestroyWindow(dialog_);
    shown_.reset();
}

void WindowsPairingPrompt::refresh(HWND owner) {
    const auto next = pending(owner);
    if (shown_ == next) return;
    if (dialog_) DestroyWindow(dialog_);
    shown_ = next;
    if (!next) return;
    const auto dialog = CreateDialogParamW(
        GetModuleHandleW(nullptr), MAKEINTRESOURCEW(2100), owner, dialog_proc,
        reinterpret_cast<LPARAM>(this));
    if (!dialog) {
        answer(next, false);
        shown_.reset();
        return;
    }
    if (pending(owner) != next) {
        DestroyWindow(dialog);
        return;
    }
    ShowWindow(dialog, SW_SHOW);
}

INT_PTR CALLBACK WindowsPairingPrompt::dialog_proc(
    HWND dialog, UINT message, WPARAM wParam, LPARAM lParam
) {
    auto* self = reinterpret_cast<WindowsPairingPrompt*>(GetWindowLongPtrW(dialog, DWLP_USER));
    if (message == WM_INITDIALOG) {
        self = reinterpret_cast<WindowsPairingPrompt*>(lParam);
        SetWindowLongPtrW(dialog, DWLP_USER, lParam);
        self->dialog_ = dialog;
        SetDlgItemTextW(dialog, 2101, self->shown_->text.c_str());
        SetFocus(GetDlgItem(dialog, IDNO));
        return FALSE;
    }
    if (!self || self->dialog_ != dialog) return FALSE;
    if (message == WM_CLOSE || (message == WM_COMMAND
        && (LOWORD(wParam) == IDNO || LOWORD(wParam) == IDCANCEL
            || (LOWORD(wParam) == IDYES && HIWORD(wParam) == BN_CLICKED
                && reinterpret_cast<HWND>(lParam) == GetDlgItem(dialog, IDYES))))) {
        self->answer(self->shown_, message == WM_COMMAND && LOWORD(wParam) == IDYES);
        DestroyWindow(dialog);
        return TRUE;
    }
    if (message == WM_NCDESTROY) {
        self->answer(self->shown_, false);
        self->dialog_ = nullptr;
        self->shown_.reset();
    }
    return FALSE;
}

}  // namespace superconnect
#endif
