#pragma once

#ifdef _WIN32

#include <d3d11.h>
#include <wrl/client.h>

#include <cstdint>

namespace superconnect {

/// Copies one WGC surface into a fresh adapter-owned BGRA texture before the capture frame is
/// released. The returned texture is safe to hand to an asynchronous encoder; it is never a
/// reference to the compositor frame-pool surface.
class WindowsSourceFrameCopy {
public:
    bool copy(
        ID3D11Device* device,
        ID3D11DeviceContext* context,
        ID3D11Texture2D* source,
        std::uint32_t width,
        std::uint32_t height,
        Microsoft::WRL::ComPtr<ID3D11Texture2D>& owned
    ) const;
};

}  // namespace superconnect

#endif
