#include "win/windows_source_picker.hpp"

#ifdef _WIN32
#include <shobjidl.h>
#include <cstdio>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Graphics.Capture.h>

namespace superconnect {
namespace capture = winrt::Windows::Graphics::Capture;
namespace foundation = winrt::Windows::Foundation;

struct WindowsSourcePicker::Impl final : std::enable_shared_from_this<Impl> {
    using Operation = foundation::IAsyncOperation<capture::GraphicsCaptureItem>;
    HWND owner = nullptr;
    WPARAM wake = 0;
    WindowsPickTicket ticket;
    capture::GraphicsCapturePicker picker{nullptr};
    Operation operation{nullptr};
    // Written once, before the pending -> selected transition. Never changed
    // during capture. This WinRT item is agile across the UI and WGC threads.
    capture::GraphicsCaptureItem selected{nullptr};
    winrt::event_token closedToken{};
    WindowsPickedSize original;
    std::wstring title;

    ~Impl() {
        if (selected && closedToken.value != 0) {
            try { selected.Closed(closedToken); } catch (...) {}
        }
    }

    void notify() const noexcept {
        // No pointers or ownership tokens cross the Win32 message queue.
        // Even a delayed wake can only inspect the view's current request.
        PostMessageW(owner, WM_COMMAND, wake, 0);
    }

    void closed() noexcept {
        if (ticket.close()) notify();
    }

    void complete(Operation const& sender, foundation::AsyncStatus status) noexcept {
        if (ticket.state() != WindowsPickState::pending) return;
        auto result = WindowsPickState::unavailable;
        try {
            if (status == foundation::AsyncStatus::Error) {
                std::fprintf(stderr, "Windows capture picker failed (0x%08lx)\n",
                    static_cast<unsigned long>(sender.ErrorCode().value));
            } else if (status == foundation::AsyncStatus::Canceled) {
                result = WindowsPickState::cancelled;
            } else if (status == foundation::AsyncStatus::Completed) {
                selected = sender.GetResults();
                if (!selected) {
                    result = WindowsPickState::cancelled;
                } else {
                    const auto weak = weak_from_this();
                    closedToken = selected.Closed([weak](auto const&, auto const&) noexcept {
                        if (auto request = weak.lock()) request->closed();
                    });
                    const auto size = selected.Size();
                    original = {size.Width, size.Height};
                    if (original.valid()) {
                        // Only the local form shows the user-selected title.
                        // It is never used for lookup, logging, or peer identity.
                        title = selected.DisplayName().c_str();
                        for (auto& ch : title) if (ch < 32) ch = L' ';
                        result = WindowsPickState::selected;
                    } else {
                        result = WindowsPickState::unsupported;
                    }
                }
            }
        } catch (...) {
            std::fprintf(stderr, "Windows capture selection unavailable (0x%08lx)\n",
                static_cast<unsigned long>(winrt::to_hresult().value));
            result = WindowsPickState::unavailable;
        }
        if (ticket.finish(result)) notify();
    }

    bool start(HWND window, WPARAM message) {
        if (!window || GetAncestor(window, GA_ROOT) != window || !IsWindowVisible(window)
            || GetWindowThreadProcessId(window, nullptr) != GetCurrentThreadId()
            || !capture::GraphicsCaptureSession::IsSupported()) return false;
        owner = window;
        wake = message;
        picker = capture::GraphicsCapturePicker{};
        winrt::check_hresult(picker.as<::IInitializeWithWindow>()->Initialize(owner));
        operation = picker.PickSingleItemAsync();
        operation.Completed([weak = weak_from_this()](auto const& sender, auto status) noexcept {
            if (auto request = weak.lock()) request->complete(sender, status);
        });
        return true;
    }
};

WindowsSourcePicker::WindowsSourcePicker() : impl_(std::make_shared<Impl>()) {}
WindowsSourcePicker::~WindowsSourcePicker() { retire(); }

std::shared_ptr<WindowsSourcePicker> WindowsSourcePicker::begin(HWND owner, WPARAM wake) noexcept {
    try {
        auto request = std::shared_ptr<WindowsSourcePicker>(new WindowsSourcePicker());
        if (request->impl_->start(owner, wake)) return request;
    } catch (...) {}
    return {};
}

void WindowsSourcePicker::retire() noexcept {
    if (impl_->ticket.retire() == WindowsPickState::pending && impl_->operation) {
        try { impl_->operation.Cancel(); } catch (...) {}
    }
}

WindowsPickState WindowsSourcePicker::state() const noexcept {
    return impl_->ticket.state();
}

WindowsPickedSize WindowsSourcePicker::size() const noexcept {
    return state() == WindowsPickState::selected ? impl_->original : WindowsPickedSize{};
}

std::wstring WindowsSourcePicker::label() const {
    if (state() != WindowsPickState::selected) return {};
    const auto& size = impl_->original;
    const auto title = impl_->title.empty() ? L"系统所选内容" : impl_->title;
    return title + L" · " + std::to_wstring(size.encoded_width()) + L"×"
        + std::to_wstring(size.encoded_height());
}

bool WindowsSourcePicker::available() const noexcept {
    if (state() != WindowsPickState::selected) return false;
    try {
        const auto actual = impl_->selected.Size();
        if (impl_->original == WindowsPickedSize{actual.Width, actual.Height}) {
            return state() == WindowsPickState::selected;
        }
    } catch (...) {}
    impl_->closed();
    return false;
}

capture::GraphicsCaptureItem WindowsSourcePicker::item() const noexcept {
    return available() ? impl_->selected : nullptr;
}
} // namespace superconnect
#endif
