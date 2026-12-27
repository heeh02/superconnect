#pragma once

#ifdef _WIN32

#include "win/windows_source_runtime.hpp"
#include "win/windows_source_view.hpp"

#include <windows.h>

#include <optional>

namespace superconnect {

/// UI-side Source owner. It records one exact share intent until the coordinator reports that
/// the Receiver has stopped; all runtime, socket, capture and codec work stays off the UI thread.
class WindowsSourceController final {
public:
    explicit WindowsSourceController(WindowsSourceRuntime& runtime) noexcept;

    bool create_controls(HWND parent);
    void destroy_controls() noexcept;
    void layout_controls();
    void displays_changed();
    void update_controls();
    void set_receiver_fullscreen(bool fullscreen);
    [[nodiscard]] bool handle_command(WPARAM wParam);
    [[nodiscard]] bool has_valid_share_request() const;
    void request_stop();

    [[nodiscard]] bool needs_receiver_stopped() const noexcept;
    [[nodiscard]] bool blocks_receiver_start() const noexcept;
    void receiver_stopped();
    [[nodiscard]] bool source_active() const noexcept;

    void shutdown() noexcept;
    [[nodiscard]] WindowsSourceRuntimeSnapshot snapshot() const noexcept;

private:
    WindowsSourceRuntime& runtime_;
    WindowsSourceView view_;
    HWND parent_ = nullptr;
    std::optional<WindowsSourceShareIntent> pendingShare_;
};

}  // namespace superconnect

#endif
