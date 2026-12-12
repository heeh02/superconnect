#pragma once

#ifdef _WIN32

#include <d3d11.h>
#include <wrl/client.h>

#include <cstdint>
#include <span>

namespace superconnect {

/// Worker-owned BGRA texture readback for the Microsoft H.264 NV12 input contract. The converter
/// keeps one staging texture on the source device and never runs on the UI thread.
class SourceBgraToNv12 {
public:
    bool configure(int width, int height);
    // Write directly into the caller's locked MF input buffer.
    [[nodiscard]] std::size_t byte_count() const noexcept;
    bool convert(ID3D11Texture2D* texture, std::span<std::uint8_t> output);
    void reset() noexcept;

private:
    bool ensure_staging(ID3D11Texture2D* texture);

    int width_ = 0;
    int height_ = 0;
    Microsoft::WRL::ComPtr<ID3D11Device> device_;
    Microsoft::WRL::ComPtr<ID3D11DeviceContext> context_;
    Microsoft::WRL::ComPtr<ID3D11Texture2D> stagingTexture_;
};

}  // namespace superconnect

#endif
