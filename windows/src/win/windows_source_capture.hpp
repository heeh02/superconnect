#pragma once

#ifdef _WIN32

#include <d3d11.h>
#include <dxgicommon.h>
#include <windows.h>
#include <wrl/client.h>

#include <cstdint>
#include <functional>
#include <memory>

namespace superconnect {

class WindowsSourcePicker;

/// One selected-source frame owned by the callback until the callback returns. The D3D11
/// texture is a fresh adapter-owned copy made before Direct3D11CaptureFrame is released, so a
/// downstream encoder never retains a frame-pool surface. systemRelativeTime100ns is the
/// compositor's WinRT TimeSpan/QPC value; it is not sampled from wall clock time by this adapter.
struct WindowsSourceFrame {
    std::uint64_t generation = 0;
    std::uint64_t sourceFrameId = 0;
    std::uint32_t width = 0;
    std::uint32_t height = 0;
    DXGI_MODE_ROTATION rotation = DXGI_MODE_ROTATION_IDENTITY;
    std::int64_t systemRelativeTime100ns = 0;
    Microsoft::WRL::ComPtr<ID3D11Texture2D> texture;
    UINT subresourceIndex = 0;
};

/// Windows Graphics Capture adapter for exactly one explicitly selected target. CreateFreeThreaded
/// keeps FrameArrived off a UI dispatcher; the adapter never sends network bytes or makes product
/// authorization decisions. The caller must provide a COM-initialized worker context.
class WindowsSourceCapture {
public:
    using FrameCallback = std::function<void(WindowsSourceFrame)>;
    using TerminalCallback = std::function<void(std::uint64_t generation)>;

    WindowsSourceCapture();
    ~WindowsSourceCapture();

    WindowsSourceCapture(const WindowsSourceCapture&) = delete;
    WindowsSourceCapture& operator=(const WindowsSourceCapture&) = delete;

    bool start(
        HMONITOR monitor,
        std::uint64_t generation,
        FrameCallback callback,
        TerminalCallback terminal = {},
        std::uint32_t maximumRate = 0
    );
    /// Shares only the item granted by the system picker. Refuses a stale or resized target.
    bool start_picked(
        const std::shared_ptr<WindowsSourcePicker>& picked,
        std::uint64_t generation,
        FrameCallback callback,
        TerminalCallback terminal = {},
        std::uint32_t maximumRate = 0
    );
    /// Capture only a visible top-level window created by this process. This narrow
    /// entry point lets the opt-in lab exercise native WGC without reading the desktop.
    /// It never falls back to a monitor or accepts another process's window.
    bool start_owned_window(
        HWND window,
        std::uint64_t generation,
        FrameCallback callback,
        TerminalCallback terminal = {},
        std::uint32_t maximumRate = 0
    );
    /// Must be called by the owner thread, never from FrameCallback or TerminalCallback. Those
    /// callbacks count as in-flight until they return, so calling stop here would self-deadlock.
    bool stop_and_drain() noexcept;
    bool running() const noexcept;

private:
    struct Impl;
    std::shared_ptr<Impl> impl_;
};

}  // namespace superconnect

#endif
