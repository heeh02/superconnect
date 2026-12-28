#pragma once

#ifdef _WIN32

#include "win/nv12_nominal_range.hpp"

#include <d3d11.h>
#include <dxgi1_2.h>
#include <wrl/client.h>

#include <cstdint>
#include <optional>
#include <span>

namespace superconnect {

struct D3DRenderSubmission {
    bool renderSubmitted = false;
    bool surfaceAccepted = false;
    // Only Present(S_OK), not a queued/dropped frame, supplies input geometry evidence.
    int presentedClientWidth = 0;
    int presentedClientHeight = 0;
};

/// NV12 → HWND presentation through the D3D11 video processor. Hardware-decoded DXGI textures stay
/// on the GPU; software-decoded NV12 uses one tightly packed upload. There is no GDI paint queue and
/// Present(DO_NOT_WAIT) drops a late frame instead of blocking decode/network work.
class D3D11VideoRenderer {
public:
    bool initialize(HWND window);
    bool configure(int videoWidth, int videoHeight);
    ID3D11Device* device() const noexcept { return device_.Get(); }
    D3DRenderSubmission present_texture(
        ID3D11Texture2D* texture, UINT subresourceIndex, Nv12NominalRange range);
    D3DRenderSubmission present_nv12(std::span<const std::uint8_t> nv12, Nv12NominalRange range);
    void resize();
    void reset();

private:
    bool rebuild_processor();
    void set_stream_range(Nv12NominalRange range);

    HWND window_ = nullptr;
    int videoWidth_ = 0;
    int videoHeight_ = 0;
    Microsoft::WRL::ComPtr<ID3D11Device> device_;
    Microsoft::WRL::ComPtr<ID3D11DeviceContext> context_;
    Microsoft::WRL::ComPtr<ID3D11VideoDevice> videoDevice_;
    Microsoft::WRL::ComPtr<ID3D11VideoContext> videoContext_;
    Microsoft::WRL::ComPtr<IDXGISwapChain1> swapChain_;
    Microsoft::WRL::ComPtr<ID3D11Texture2D> inputTexture_;
    Microsoft::WRL::ComPtr<ID3D11VideoProcessorEnumerator> processorEnumerator_;
    Microsoft::WRL::ComPtr<ID3D11VideoProcessor> processor_;
    D3D11_VIDEO_PROCESSOR_COLOR_SPACE initialStreamSpace_{};
    std::optional<Nv12NominalRange> appliedRange_;
};

}  // namespace superconnect

#endif
