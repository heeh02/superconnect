#include "win/windows_source_capture.hpp"
#include "win/windows_source_capture_device.hpp"
#include "win/windows_source_frame_copy.hpp"

#ifdef _WIN32

#include <d3d11.h>
#include <windows.graphics.capture.interop.h>
#include <windows.graphics.directx.direct3d11.interop.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Graphics.Capture.h>
#include <winrt/Windows.Graphics.DirectX.Direct3D11.h>
#include <winrt/base.h>

#include <condition_variable>
#include <mutex>
#include <optional>
#include <utility>

namespace superconnect {
namespace {

namespace capture = winrt::Windows::Graphics::Capture;
namespace direct3d = winrt::Windows::Graphics::DirectX::Direct3D11;
namespace foundation = winrt::Windows::Foundation;

using NativeDxgiInterfaceAccess =
    ::Windows::Graphics::DirectX::Direct3D11::IDirect3DDxgiInterfaceAccess;

struct MonitorOrientation {
    DXGI_MODE_ROTATION rotation = DXGI_MODE_ROTATION_IDENTITY;
};

std::optional<MonitorOrientation> monitor_orientation(HMONITOR monitor) {
    if (monitor == nullptr) return std::nullopt;
    MONITORINFOEXW monitorInfo{};
    monitorInfo.cbSize = sizeof(monitorInfo);
    if (!GetMonitorInfoW(monitor, &monitorInfo)) return std::nullopt;
    DEVMODEW displayMode{};
    displayMode.dmSize = sizeof(displayMode);
    MonitorOrientation result;
    if (EnumDisplaySettingsW(
            monitorInfo.szDevice, ENUM_CURRENT_SETTINGS, &displayMode)
        && (displayMode.dmFields & DM_DISPLAYORIENTATION) != 0) {
        switch (displayMode.dmDisplayOrientation) {
        case DMDO_90:
            result.rotation = DXGI_MODE_ROTATION_ROTATE90;
            break;
        case DMDO_180:
            result.rotation = DXGI_MODE_ROTATION_ROTATE180;
            break;
        case DMDO_270:
            result.rotation = DXGI_MODE_ROTATION_ROTATE270;
            break;
        default:
            result.rotation = DXGI_MODE_ROTATION_IDENTITY;
            break;
        }
    }
    return result;
}

template<typename WinrtObject>
void close_if_supported(WinrtObject const& object) noexcept {
    if (!object) return;
    try {
        auto closable = object.template try_as<foundation::IClosable>();
        if (closable) closable.Close();
    } catch (...) {
    }
}

capture::GraphicsCaptureItem capture_item_for_monitor(HMONITOR monitor) {
    auto factory = winrt::get_activation_factory<capture::GraphicsCaptureItem>();
    auto interop = factory.as<IGraphicsCaptureItemInterop>();
    capture::GraphicsCaptureItem item{nullptr};
    winrt::check_hresult(interop->CreateForMonitor(
        monitor,
        winrt::guid_of<capture::GraphicsCaptureItem>(),
        reinterpret_cast<void**>(winrt::put_abi(item))
    ));
    return item;
}

capture::GraphicsCaptureItem capture_item_for_owned_window(HWND window) {
    const auto valid = [window] {
        DWORD process = 0;
        return window && GetWindowThreadProcessId(window, &process)
            && process == GetCurrentProcessId() && GetAncestor(window, GA_ROOT) == window
            && IsWindowVisible(window) && !IsIconic(window);
    };
    if (!valid()) return nullptr;
    const auto factory = winrt::get_activation_factory<capture::GraphicsCaptureItem>();
    const auto interop = factory.as<IGraphicsCaptureItemInterop>();
    capture::GraphicsCaptureItem item{nullptr};
    winrt::check_hresult(interop->CreateForWindow(
        window, winrt::guid_of<capture::GraphicsCaptureItem>(),
        reinterpret_cast<void**>(winrt::put_abi(item))));
    if (!valid()) return nullptr;
    return item;
}

direct3d::IDirect3DDevice graphics_device_from_d3d11(
    ID3D11Device* device
) {
    Microsoft::WRL::ComPtr<IDXGIDevice> dxgiDevice;
    winrt::check_hresult(device->QueryInterface(IID_PPV_ARGS(&dxgiDevice)));
    IInspectable* inspectable = nullptr;
    winrt::check_hresult(CreateDirect3D11DeviceFromDXGIDevice(
        dxgiDevice.Get(), &inspectable
    ));
    return direct3d::IDirect3DDevice{
        inspectable,
        winrt::take_ownership_from_abi,
    };
}

}  // namespace

struct WindowsSourceCapture::Impl : std::enable_shared_from_this<Impl> {
    using FramePool = capture::Direct3D11CaptureFramePool;
    using Session = capture::GraphicsCaptureSession;

    struct CallbackGuard {
        Impl& owner;
        ~CallbackGuard() { owner.leave_callback(); }
    };

    mutable std::mutex mutex;
    std::condition_variable callbacksDrained;
    std::uint64_t generation = 0;
    // Even a caller reusing a generation cannot admit events queued by a prior pool.
    std::uint64_t registration = 0;
    std::uint64_t nextFrameId = 0;
    std::uint32_t currentWidth = 0;
    std::uint32_t currentHeight = 0;
    DXGI_MODE_ROTATION rotation = DXGI_MODE_ROTATION_IDENTITY;
    FrameCallback callback;
    TerminalCallback terminalCallback;
    std::size_t callbacksInFlight = 0;
    bool running = false;
    bool stopping = false;
    bool terminalReported = false;
    winrt::event_token frameArrivedToken{};
    winrt::event_token itemClosedToken{};
    capture::GraphicsCaptureItem item{nullptr};
    FramePool framePool{nullptr};
    Session session{nullptr};
    direct3d::IDirect3DDevice graphicsDevice{nullptr};
    Microsoft::WRL::ComPtr<ID3D11Device> d3dDevice;
    Microsoft::WRL::ComPtr<ID3D11DeviceContext> d3dContext;
    WindowsSourceFrameCopy frameCopy;

    bool start(
        HMONITOR monitor,
        HWND ownedWindow,
        std::uint64_t requestedGeneration,
        FrameCallback handler,
        TerminalCallback terminalHandler,
        std::uint32_t maximumRate
    ) {
        if ((monitor == nullptr) == (ownedWindow == nullptr)
            || requestedGeneration == 0 || !handler) return false;
        {
            std::scoped_lock lock(mutex);
            if (running || stopping || framePool) return false;
        }

        try {
            const auto orientation = ownedWindow ? std::optional{MonitorOrientation{}}
                                                 : monitor_orientation(monitor);
            if (!orientation) return false;

            Microsoft::WRL::ComPtr<ID3D11Device> localDevice;
            Microsoft::WRL::ComPtr<ID3D11DeviceContext> localContext;
            if (!create_windows_source_capture_device(localDevice, localContext)) return false;
            auto localGraphicsDevice = graphics_device_from_d3d11(localDevice.Get());
            auto localItem = ownedWindow ? capture_item_for_owned_window(ownedWindow)
                                         : capture_item_for_monitor(monitor);
            if (!localItem) return false;
            const auto size = localItem.Size();
            if (size.Width <= 0 || size.Height <= 0) return false;
            auto localPool = FramePool::CreateFreeThreaded(
                localGraphicsDevice,
                winrt::Windows::Graphics::DirectX::DirectXPixelFormat::B8G8R8A8UIntNormalized,
                2,
                size
            );
            auto localSession = localPool.CreateCaptureSession(localItem);
            // Avoid copying every monitor refresh when sharing a lower-rate stream.
            // Older Windows versions still use the worker's latest-frame pacing.
#if defined(NTDDI_WIN11_GE)
            if (maximumRate) {
                if (auto pacing = localSession.try_as<capture::IGraphicsCaptureSession5>()) {
                    try {
                        // WGC enforces a minimum interval, not a target rate.
                        // A slightly early compositor tick must not skip an entire
                        // refresh. The source worker still enforces the exact cap.
                        pacing.MinUpdateInterval(foundation::TimeSpan{9'000'000 / maximumRate});
                    } catch (const winrt::hresult_error&) {
                        OutputDebugStringW(L"Superconnect: WGC cadence hint unavailable\n");
                    }
                }
            }
#else
            static_cast<void>(maximumRate);
#endif
            {
                std::scoped_lock lock(mutex);
                if (running || stopping || framePool) return false;
                generation = requestedGeneration;
                nextFrameId = 0;
                currentWidth = static_cast<std::uint32_t>(size.Width);
                currentHeight = static_cast<std::uint32_t>(size.Height);
                rotation = orientation->rotation;
                callback = std::move(handler);
                terminalCallback = std::move(terminalHandler);
                terminalReported = false;
                d3dDevice = std::move(localDevice);
                d3dContext = std::move(localContext);
                graphicsDevice = localGraphicsDevice;
                item = localItem;
                framePool = localPool;
                session = localSession;
                // Revoking a WinRT event does not recall a delegate already queued
                // on another thread. Retain state only during dispatch, and admit
                // that dispatch under the same lock that closes this registration.
                const auto weak = weak_from_this();
                const auto id = ++registration;
                itemClosedToken = item.Closed(
                    [weak, id](capture::GraphicsCaptureItem const&, foundation::IInspectable const&) {
                        if (const auto owner = weak.lock()) owner->on_item_closed(id);
                    }
                );
                frameArrivedToken = framePool.FrameArrived(
                    [weak, id](FramePool const& sender, foundation::IInspectable const&) {
                        if (const auto owner = weak.lock()) owner->on_frame_arrived(sender, id);
                    }
                );
                stopping = false;
                running = true;
            }
            session.StartCapture();
            return true;
        } catch (...) {
            stop_and_drain();
            return false;
        }
    }

    void on_item_closed(std::uint64_t id) noexcept {
        {
            std::scoped_lock lock(mutex);
            if (id != registration || !running || stopping || generation == 0) return;
            ++callbacksInFlight;
        }
        CallbackGuard guard{*this};
        report_terminal();
    }

    void report_terminal() noexcept {
        TerminalCallback handler;
        std::uint64_t terminalGeneration = 0;
        {
            std::scoped_lock lock(mutex);
            if (terminalReported || stopping || generation == 0) return;
            terminalReported = true;
            running = false;
            callback = nullptr;
            handler = terminalCallback;
            terminalGeneration = generation;
        }
        if (handler) {
            try {
                handler(terminalGeneration);
            } catch (...) {
                // Terminal notification is advisory to the owner; it must not unwind through ABI.
            }
        }
    }

    void on_frame_arrived(FramePool const& sender, std::uint64_t id) noexcept {
        {
            std::scoped_lock lock(mutex);
            if (id != registration || !running || stopping || generation == 0) return;
            ++callbacksInFlight;
        }
        CallbackGuard guard{*this};

        try {
            auto frame = sender.TryGetNextFrame();
            if (!frame) return;
            const auto contentSize = frame.ContentSize();
            if (contentSize.Width <= 0 || contentSize.Height <= 0) {
                report_terminal();
                return;
            }
            const auto compositorTime = frame.SystemRelativeTime().count();
            if (compositorTime < 0) {
                report_terminal();
                return;
            }

            // A VIDEO_CONFIG fixes geometry for the generation. Do not
            // reconfigure the pool while the encoder still expects the old size.
            if (currentWidth != static_cast<std::uint32_t>(contentSize.Width)
                || currentHeight != static_cast<std::uint32_t>(contentSize.Height)) {
                report_terminal();
                return;
            }

            auto surface = frame.Surface();
            Microsoft::WRL::ComPtr<NativeDxgiInterfaceAccess> surfaceAccess;
            auto* inspectable = reinterpret_cast<IUnknown*>(winrt::get_abi(surface));
            if (inspectable == nullptr
                || FAILED(inspectable->QueryInterface(IID_PPV_ARGS(&surfaceAccess)))) {
                report_terminal();
                return;
            }
            Microsoft::WRL::ComPtr<ID3D11Texture2D> sourceTexture;
            UINT subresourceIndex = 0;
            if (FAILED(surfaceAccess->GetInterface(
                    IID_PPV_ARGS(&sourceTexture)))) {
                report_terminal();
                return;
            }
            Microsoft::WRL::ComPtr<ID3D11Texture2D> ownedTexture;
            if (!frameCopy.copy(
                    d3dDevice.Get(), d3dContext.Get(), sourceTexture.Get(),
                    static_cast<std::uint32_t>(contentSize.Width),
                    static_cast<std::uint32_t>(contentSize.Height), ownedTexture)) {
                report_terminal();
                return;
            }
            // Direct3D11CaptureFrame and its surface wrapper are now released; only the texture
            // copy survives into the callback. This bounds the compositor frame lifetime and
            // prevents the pool from recycling the callback's pixels.
            surface = nullptr;
            frame = nullptr;
            surfaceAccess.Reset();
            sourceTexture.Reset();
            if (!ownedTexture) return;

            FrameCallback handler;
            WindowsSourceFrame result;
            {
                std::scoped_lock lock(mutex);
                if (!running || stopping || generation == 0) return;
                handler = callback;
                result.generation = generation;
                result.sourceFrameId = ++nextFrameId;
                result.width = currentWidth;
                result.height = currentHeight;
                result.rotation = rotation;
                result.systemRelativeTime100ns = compositorTime;
                result.texture = std::move(ownedTexture);
                result.subresourceIndex = subresourceIndex;
            }
            if (handler) {
                try {
                    handler(std::move(result));
                } catch (...) {
                    // Native consumer exceptions must not unwind through the WinRT event ABI.
                }
            }
        } catch (...) {
            // WGC item closure and device removal are terminal for this generation. The owner
            // decides whether to start a new generation; no fallback capture path is created.
            report_terminal();
        }
    }

    void leave_callback() noexcept {
        std::scoped_lock lock(mutex);
        if (callbacksInFlight == 0) return;
        --callbacksInFlight;
        if (callbacksInFlight == 0) callbacksDrained.notify_all();
    }

    bool stop_and_drain() noexcept {
        FramePool pool{nullptr};
        Session captureSession{nullptr};
        capture::GraphicsCaptureItem captureItem{nullptr};
        winrt::event_token token{};
        winrt::event_token closedToken{};
        {
            std::scoped_lock lock(mutex);
            if (!running && !stopping && !framePool && !session && !item) return true;
            stopping = true;
            running = false;
            generation = 0;
            callback = nullptr;
            terminalCallback = nullptr;
            pool = framePool;
            captureSession = session;
            captureItem = item;
            token = frameArrivedToken;
            closedToken = itemClosedToken;
        }

        try {
            if (pool && token.value != 0) pool.FrameArrived(token);
        } catch (...) {
            // The in-flight count remains the lifetime fence even if event removal reports a
            // closed-pool error.
        }

        try {
            if (captureItem && closedToken.value != 0) captureItem.Closed(closedToken);
        } catch (...) {
            // The object release below remains the final lifetime fence if removal is unavailable.
        }

        {
            std::unique_lock lock(mutex);
            callbacksDrained.wait(lock, [this] { return callbacksInFlight == 0; });
            frameArrivedToken = {};
            itemClosedToken = {};
            framePool = nullptr;
            session = nullptr;
            item = nullptr;
            graphicsDevice = nullptr;
            d3dContext.Reset();
            d3dDevice.Reset();
            currentWidth = 0;
            currentHeight = 0;
            nextFrameId = 0;
            rotation = DXGI_MODE_ROTATION_IDENTITY;
            terminalReported = false;
            stopping = false;
        }
        // Keep shutdown/release outside the state lock; the callback fence has already closed.
        try {
            // Both types are IClosable on supported Windows builds. Querying IClosable keeps this
            // source compatible with SDK projections that omit the convenience Close method.
            close_if_supported(captureSession);
            close_if_supported(pool);
            captureSession = nullptr;
            pool = nullptr;
        } catch (...) {
            return false;
        }
        return true;
    }

    bool is_running() const noexcept {
        std::scoped_lock lock(mutex);
        return running && !stopping;
    }
};

WindowsSourceCapture::WindowsSourceCapture() : impl_(std::make_shared<Impl>()) {}

WindowsSourceCapture::~WindowsSourceCapture() { impl_->stop_and_drain(); }

bool WindowsSourceCapture::start(
    HMONITOR monitor,
    std::uint64_t generation,
    FrameCallback callback,
    TerminalCallback terminal,
    std::uint32_t maximumRate
) {
    return impl_->start(
        monitor, nullptr, generation, std::move(callback), std::move(terminal), maximumRate
    );
}

bool WindowsSourceCapture::start_owned_window(
    HWND window,
    std::uint64_t generation,
    FrameCallback callback,
    TerminalCallback terminal,
    std::uint32_t maximumRate
) {
    return impl_->start(
        nullptr, window, generation, std::move(callback), std::move(terminal), maximumRate
    );
}

bool WindowsSourceCapture::stop_and_drain() noexcept {
    return impl_->stop_and_drain();
}

bool WindowsSourceCapture::running() const noexcept {
    return impl_->is_running();
}

}  // namespace superconnect

#endif
