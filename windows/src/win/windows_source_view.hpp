#pragma once

#ifdef _WIN32

#include "win/windows_source_runtime.hpp"

#include <windows.h>

#include <cstdint>
#include <functional>
#include <optional>
#include <string>
#include <vector>

namespace superconnect {

const wchar_t* windows_source_state_text(WindowsSourceRuntimeState state) noexcept;

using WindowsSourceMonitorOption = WindowsSourceMonitorSelection;

/// Source controls collect a receiver host and an explicit monitor or system picker target.
/// They never enumerate the network or run capture, codec or socket work. The controller owns the
/// receiver-stop barrier before a share intent reaches WindowsSourceRuntime.
class WindowsSourceView final {
public:
    static constexpr int endpointControl = 5201;
    static constexpr int monitorControl = 5202;
    static constexpr int shareControl = 5203;
    static constexpr int stopControl = 5204;
    static constexpr int statusControl = 5205;
    static constexpr int pickerControl = 5206;
    static constexpr int pickerWake = 5207;

    using ShareHandler = std::function<void(WindowsSourceShareIntent)>;
    using StopHandler = std::function<void()>;

    bool create_controls(HWND parent, ShareHandler share, StopHandler stop);
    void destroy_controls() noexcept;
    void cancel_picker() noexcept;
    void layout_controls();
    [[nodiscard]] bool refresh_monitors();
    [[nodiscard]] bool update_monitors(std::vector<WindowsSourceMonitorOption> monitors);
    [[nodiscard]] static bool monitor_available(const WindowsSourceMonitorSelection& expected);
    void update_controls(
        const WindowsSourceRuntimeSnapshot& snapshot,
        bool waitingReceiverStopped
    );
    void set_receiver_fullscreen(bool fullscreen);
    [[nodiscard]] bool handle_command(WPARAM wParam);

    [[nodiscard]] std::optional<WindowsSourceShareIntent> selected_intent() const;
    [[nodiscard]] static std::vector<WindowsSourceMonitorOption> enumerate_monitors();

private:
    [[nodiscard]] std::optional<WindowsSourceMonitorOption> selected_monitor() const;
    void begin_picker();
    void picker_changed();
    [[nodiscard]] bool show_picked_target();
    [[nodiscard]] bool has_picked_target() const;
    bool displayChanged_ = false;
    bool pickerFailed_ = false;
    bool pickerClosed_ = false;
    bool sourceBusy_ = false;
    std::shared_ptr<WindowsSourcePicker> picker_;
    HWND parent_ = nullptr;
    HWND endpointLabel_ = nullptr;
    HWND endpointEdit_ = nullptr;
    HWND monitorLabel_ = nullptr;
    HWND monitorCombo_ = nullptr;
    HWND pickerButton_ = nullptr;
    HWND shareButton_ = nullptr;
    HWND stopButton_ = nullptr;
    HWND statusStatic_ = nullptr;
    ShareHandler shareHandler_;
    StopHandler stopHandler_;
    bool receiverFullscreen_ = false;
    bool invalidEndpoint_ = false;
    std::vector<WindowsSourceMonitorOption> monitors_;
};

}  // namespace superconnect

#endif
