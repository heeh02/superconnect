#pragma once

#ifdef _WIN32
#include "win/windows_receiver_server.hpp"

#include <windows.h>

namespace superconnect {

// One listener, one UI thread. Only the UI owns the dialog and only the listener
// evaluates the admission gate. Stale wakeups carry no pointers or decisions.
class WindowsPairingPrompt final {
public:
    static constexpr UINT wakeMessage = WM_APP + 8;

    struct Request final {
        std::wstring text;
        HWND owner;
        std::optional<bool> answer;
    };
    using Ticket = std::shared_ptr<Request>;

    [[nodiscard]] bool ask(HWND owner, std::wstring text, const WindowsPairingWindow& window);
    [[nodiscard]] Ticket pending(HWND owner);
    void answer(const Ticket& ticket, bool allow);
    void refresh(HWND owner);
    void dismiss() noexcept;

private:
    static INT_PTR CALLBACK dialog_proc(HWND dialog, UINT message, WPARAM wParam, LPARAM lParam);
    std::mutex mutex_;
    std::condition_variable changed_;
    Ticket request_;
    // UI thread only.
    Ticket shown_;
    HWND dialog_ = nullptr;
};

}  // namespace superconnect
#endif
