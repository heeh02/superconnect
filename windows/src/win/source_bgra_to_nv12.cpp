#include "win/source_bgra_to_nv12.hpp"

#ifdef _WIN32

#include <d3d10.h>

#include <algorithm>

namespace superconnect {
namespace {

std::uint8_t clamp_byte(int value) {
    return static_cast<std::uint8_t>(std::clamp(value, 0, 255));
}

}  // namespace

bool SourceBgraToNv12::configure(int width, int height) {
    if (width <= 0 || height <= 0 || width % 2 != 0 || height % 2 != 0) return false;
    reset();
    width_ = width;
    height_ = height;
    return true;
}

bool SourceBgraToNv12::ensure_staging(ID3D11Texture2D* texture) {
    D3D11_TEXTURE2D_DESC desc{};
    texture->GetDesc(&desc);
    if (desc.Format != DXGI_FORMAT_B8G8R8A8_UNORM
        || desc.Width != static_cast<UINT>(width_)
        || desc.Height != static_cast<UINT>(height_)
        || desc.ArraySize != 1 || desc.MipLevels != 1) return false;

    Microsoft::WRL::ComPtr<ID3D11Device> sourceDevice;
    texture->GetDevice(&sourceDevice);
    if (!sourceDevice) return false;
    if (!device_) {
        device_ = sourceDevice;
        device_->GetImmediateContext(&context_);
        Microsoft::WRL::ComPtr<ID3D10Multithread> multithread;
        if (SUCCEEDED(device_.As(&multithread))) multithread->SetMultithreadProtected(TRUE);
    } else {
        Microsoft::WRL::ComPtr<IUnknown> sourceIdentity;
        Microsoft::WRL::ComPtr<IUnknown> targetIdentity;
        if (FAILED(sourceDevice.As(&sourceIdentity))
            || FAILED(device_.As(&targetIdentity))
            || sourceIdentity.Get() != targetIdentity.Get()) return false;
    }
    if (stagingTexture_) return true;
    desc.Usage = D3D11_USAGE_STAGING;
    desc.BindFlags = 0;
    desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    desc.MiscFlags = 0;
    return SUCCEEDED(device_->CreateTexture2D(
        &desc, nullptr, &stagingTexture_));
}

bool SourceBgraToNv12::convert(
    ID3D11Texture2D* texture,
    std::vector<std::uint8_t>& output
) {
    if (texture == nullptr || !ensure_staging(texture)) return false;
    context_->CopyResource(stagingTexture_.Get(), texture);
    context_->Flush();
    D3D11_MAPPED_SUBRESOURCE mapped{};
    if (FAILED(context_->Map(stagingTexture_.Get(), 0, D3D11_MAP_READ, 0, &mapped))) return false;

    const std::size_t width = static_cast<std::size_t>(width_);
    const std::size_t height = static_cast<std::size_t>(height_);
    output.resize(width * height * 3 / 2);
    const auto* source = static_cast<const std::uint8_t*>(mapped.pData);
    auto* yPlane = output.data();
    auto* uvPlane = yPlane + width * height;
    for (std::size_t y = 0; y < height; y += 2) {
        for (std::size_t x = 0; x < width; x += 2) {
            int blue = 0;
            int green = 0;
            int red = 0;
            for (std::size_t dy = 0; dy < 2; ++dy) {
                const auto* row = source + (y + dy) * mapped.RowPitch;
                for (std::size_t dx = 0; dx < 2; ++dx) {
                    const auto* pixel = row + (x + dx) * 4;
                    blue += pixel[0];
                    green += pixel[1];
                    red += pixel[2];
                    yPlane[(y + dy) * width + x + dx] = clamp_byte(
                        ((47 * pixel[2] + 157 * pixel[1] + 16 * pixel[0] + 128) >> 8) + 16);
                }
            }
            const std::size_t offset = (y / 2) * width + x;
            uvPlane[offset + 0] = clamp_byte(((-26 * (red / 4) - 87 * (green / 4)
                + 112 * (blue / 4) + 128) >> 8) + 128);
            uvPlane[offset + 1] = clamp_byte(((112 * (red / 4) - 102 * (green / 4)
                - 10 * (blue / 4) + 128) >> 8) + 128);
        }
    }
    context_->Unmap(stagingTexture_.Get(), 0);
    return true;
}

void SourceBgraToNv12::reset() noexcept {
    stagingTexture_.Reset();
    context_.Reset();
    device_.Reset();
    width_ = 0;
    height_ = 0;
}

}  // namespace superconnect

#endif
