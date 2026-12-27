#pragma once
#ifdef _WIN32
#include "win/windows_receiver_runtime.hpp"
#include "win/windows_receiver_view.hpp"
#include "win/windows_window_controller.hpp"
#include "win/windows_phone_control.hpp"
#include <string>

namespace superconnect {
class WindowsMirrorWindow final {
public:
    using Runtime = std::function<WindowsReceiverRuntimeContext()>;
    bool create(Runtime runtime, std::function<void()> stop);
    void destroy();
    void show();
    void refresh();
    HWND hwnd() const noexcept { return window_; }
    std::atomic<HWND>& window_owner() noexcept { return publishedWindow_; }
    bool active() const;
private:
    static LRESULT CALLBACK proc(HWND, UINT, WPARAM, LPARAM);
    LRESULT message(UINT, WPARAM, LPARAM);
    void stop_and_hide();
    void fullscreen(bool exit);
    Runtime runtime_;
    std::function<void()> stop_;
    HWND window_ = nullptr;
    std::atomic<HWND> publishedWindow_{nullptr};
    HMENU menu_ = nullptr;
    std::wstring title_;
    WindowsReceiverView view_;
    WindowsWindowController controller_;
    WindowsPhoneControl phone_;
    bool suppressShow_ = false;
    std::uint64_t sessionGeneration_ = 0;
};
} // namespace superconnect
#endif
