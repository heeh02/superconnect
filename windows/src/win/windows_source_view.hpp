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

struct WindowsSourceMonitorOption final {
    HMONITOR monitor = nullptr;
    std::wstring name;
    std::uint32_t width = 0;
    std::uint32_t height = 0;
    DXGI_MODE_ROTATION rotation = DXGI_MODE_ROTATION_IDENTITY;
};

/// The native Source controls only collect a receiver host and an explicitly selected monitor.
/// They never enumerate the network or run capture, codec or socket work. The controller owns the
/// receiver-stop barrier before a share intent reaches WindowsSourceRuntime.
class WindowsSourceView final {
public:
    static constexpr int endpointControl = 5201;
    static constexpr int monitorControl = 5202;
    static constexpr int shareControl = 5203;
    static constexpr int stopControl = 5204;
    static constexpr int statusControl = 5205;

    using ShareHandler = std::function<void(WindowsSourceShareIntent)>;
    using StopHandler = std::function<void()>;

    bool create_controls(HWND parent, ShareHandler share, StopHandler stop);
    void destroy_controls() noexcept;
    void layout_controls();
    void update_controls(
        const WindowsSourceRuntimeSnapshot& snapshot,
        bool sourceAuthorized,
        bool waitingReceiverStopped
    );
    void set_receiver_fullscreen(bool fullscreen);
    [[nodiscard]] bool handle_command(WPARAM wParam);

    [[nodiscard]] std::optional<WindowsSourceShareIntent> selected_intent() const;
    [[nodiscard]] static std::vector<WindowsSourceMonitorOption> enumerate_monitors();

private:
    HWND parent_ = nullptr;
    HWND endpointLabel_ = nullptr;
    HWND endpointEdit_ = nullptr;
    HWND monitorLabel_ = nullptr;
    HWND monitorCombo_ = nullptr;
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
