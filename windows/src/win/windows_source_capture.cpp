#include "win/windows_source_capture.hpp"
#include "win/windows_source_frame_copy.hpp"

#ifdef _WIN32

#include <d3d10.h>
#include <d3d11.h>
#include <windows.graphics.capture.interop.h>
#include <windows.graphics.directx.direct3d11.interop.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Graphics.Capture.h>
#include <winrt/Windows.Graphics.DirectX.Direct3D11.h>
#include <winrt/base.h>

#include <condition_variable>
#include <iterator>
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

bool create_capture_device(
    Microsoft::WRL::ComPtr<ID3D11Device>& device,
    Microsoft::WRL::ComPtr<ID3D11DeviceContext>& context
) {
    UINT flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT;
#if defined(_DEBUG)
    flags |= D3D11_CREATE_DEVICE_DEBUG;
#endif
    const D3D_FEATURE_LEVEL levels[]{
        D3D_FEATURE_LEVEL_11_1,
        D3D_FEATURE_LEVEL_11_0,
    };
    D3D_FEATURE_LEVEL selected{};
    HRESULT result = D3D11CreateDevice(
        nullptr,
        D3D_DRIVER_TYPE_HARDWARE,
        nullptr,
        flags,
        levels,
        static_cast<UINT>(std::size(levels)),
        D3D11_SDK_VERSION,
        &device,
        &selected,
        &context
    );
#if defined(_DEBUG)
    if (FAILED(result)) {
        flags &= ~D3D11_CREATE_DEVICE_DEBUG;
        result = D3D11CreateDevice(
            nullptr,
            D3D_DRIVER_TYPE_HARDWARE,
            nullptr,
            flags,
            levels,
            static_cast<UINT>(std::size(levels)),
            D3D11_SDK_VERSION,
            &device,
            &selected,
            &context
        );
    }
#endif
    if (FAILED(result)) return false;
    Microsoft::WRL::ComPtr<ID3D10Multithread> multithread;
    if (SUCCEEDED(device.As(&multithread))) {
        multithread->SetMultithreadProtected(TRUE);
    }
    return true;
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

struct WindowsSourceCapture::Impl {
    using FramePool = capture::Direct3D11CaptureFramePool;
    using Session = capture::GraphicsCaptureSession;

    struct CallbackGuard {
        Impl& owner;
        ~CallbackGuard() { owner.leave_callback(); }
    };

    mutable std::mutex mutex;
    std::condition_variable callbacksDrained;
    std::uint64_t generation = 0;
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

    ~Impl() { stop_and_drain(); }

    bool start(
        HMONITOR monitor,
        std::uint64_t requestedGeneration,
        FrameCallback handler,
        TerminalCallback terminalHandler
    ) {
        if (monitor == nullptr || requestedGeneration == 0 || !handler) return false;
        {
            std::scoped_lock lock(mutex);
            if (running || stopping) return false;
        }

        try {
            const auto orientation = monitor_orientation(monitor);
            if (!orientation) return false;

            Microsoft::WRL::ComPtr<ID3D11Device> localDevice;
            Microsoft::WRL::ComPtr<ID3D11DeviceContext> localContext;
            if (!create_capture_device(localDevice, localContext)) return false;
            auto localGraphicsDevice = graphics_device_from_d3d11(localDevice.Get());
            auto localItem = capture_item_for_monitor(monitor);
            const auto size = localItem.Size();
            if (size.Width <= 0 || size.Height <= 0) return false;
            auto localPool = FramePool::CreateFreeThreaded(
                localGraphicsDevice,
                winrt::Windows::Graphics::DirectX::DirectXPixelFormat::B8G8R8A8UIntNormalized,
                2,
                size
            );
            auto localSession = localPool.CreateCaptureSession(localItem);

            {
                std::scoped_lock lock(mutex);
                if (running || stopping) return false;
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
                itemClosedToken = item.Closed(
                    [this](capture::GraphicsCaptureItem const&, foundation::IInspectable const&) {
                        on_item_closed();
                    }
                );
                frameArrivedToken = framePool.FrameArrived(
                    [this](FramePool const& sender, foundation::IInspectable const&) {
                        on_frame_arrived(sender);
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

    void on_item_closed() noexcept {
        {
            std::scoped_lock lock(mutex);
            if (!running || stopping || generation == 0) return;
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

    void on_frame_arrived(FramePool const& sender) noexcept {
        {
            std::scoped_lock lock(mutex);
            if (!running || stopping || generation == 0) return;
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

            direct3d::IDirect3DDevice device{nullptr};
            bool sizeChanged = false;
            {
                std::scoped_lock lock(mutex);
                if (!running || stopping || generation == 0) return;
                sizeChanged = currentWidth != static_cast<std::uint32_t>(contentSize.Width)
                    || currentHeight != static_cast<std::uint32_t>(contentSize.Height);
                if (sizeChanged) {
                    currentWidth = static_cast<std::uint32_t>(contentSize.Width);
                    currentHeight = static_cast<std::uint32_t>(contentSize.Height);
                    device = graphicsDevice;
                }
            }
            if (sizeChanged) {
                // Release the current frame before the documented pool recreation. The next
                // frame is the first one delivered at the new rendered content size.
                frame = nullptr;
                sender.Recreate(
                    device,
                    winrt::Windows::Graphics::DirectX::DirectXPixelFormat::B8G8R8A8UIntNormalized,
                    2,
                    contentSize
                );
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

WindowsSourceCapture::WindowsSourceCapture() : impl_(std::make_unique<Impl>()) {}

WindowsSourceCapture::~WindowsSourceCapture() = default;

bool WindowsSourceCapture::start(
    HMONITOR monitor,
    std::uint64_t generation,
    FrameCallback callback,
    TerminalCallback terminal
) {
    return impl_->start(
        monitor, generation, std::move(callback), std::move(terminal)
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
