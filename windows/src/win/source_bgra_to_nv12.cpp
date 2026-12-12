#include "win/source_bgra_to_nv12.hpp"

#ifdef _WIN32

#include <d3d10.h>

#include <algorithm>
#include <limits>

#if defined(_M_X64) || defined(__SSE2__)
#include <emmintrin.h>
#endif

namespace superconnect {
namespace {

std::uint8_t clamp_byte(int value) {
    return static_cast<std::uint8_t>(std::clamp(value, 0, 255));
}

#if defined(_M_X64) || defined(__SSE2__)
// Eight pixels per row. The coefficients, floor of the 2x2 average and
// rounding match the scalar tail. Alpha is ignored, including on HDR desktops
// already converted by WGC to BGRA8.
struct Channels {
    __m128i b, g, r;
};

Channels load_channels(const std::uint8_t* row) {
    const auto first = _mm_loadu_si128(reinterpret_cast<const __m128i*>(row));
    const auto second = _mm_loadu_si128(reinterpret_cast<const __m128i*>(row + 16));
    const auto mask = _mm_set1_epi32(255);
    const auto channel = [mask](__m128i lo, __m128i hi) {
        return _mm_packs_epi32(_mm_and_si128(lo, mask), _mm_and_si128(hi, mask));
    };
    return {
        channel(first, second),
        channel(_mm_srli_epi32(first, 8), _mm_srli_epi32(second, 8)),
        channel(_mm_srli_epi32(first, 16), _mm_srli_epi32(second, 16)),
    };
}

__m128i weighted(const Channels& c, short blue, short green, short red) {
    auto value = _mm_add_epi16(_mm_set1_epi16(128), _mm_mullo_epi16(c.b, _mm_set1_epi16(blue)));
    value = _mm_add_epi16(value, _mm_mullo_epi16(c.g, _mm_set1_epi16(green)));
    return _mm_add_epi16(value, _mm_mullo_epi16(c.r, _mm_set1_epi16(red)));
}

void luma(const Channels& c, std::uint8_t* out) {
    // Unsigned 16-bit sum never exceeds 56228. Only chroma uses a signed shift.
    const auto y = _mm_add_epi16(_mm_srli_epi16(weighted(c, 16, 157, 47), 8), _mm_set1_epi16(16));
    _mm_storel_epi64(reinterpret_cast<__m128i*>(out), _mm_packus_epi16(y, y));
}

void chroma(const Channels& top, const Channels& bottom, std::uint8_t* out) {
    const auto average = [](__m128i a, __m128i b) {
        const auto sums = _mm_madd_epi16(_mm_add_epi16(a, b), _mm_set1_epi16(1));
        const auto values = _mm_srli_epi32(sums, 2);
        return _mm_packs_epi32(values, values);
    };
    const Channels avg{
        average(top.b, bottom.b), average(top.g, bottom.g), average(top.r, bottom.r)};
    const auto u = weighted(avg, 112, -87, -26);
    const auto v = weighted(avg, -10, -102, 112);
    const auto uv = _mm_add_epi16(_mm_srai_epi16(_mm_unpacklo_epi16(u, v), 8), _mm_set1_epi16(128));
    _mm_storel_epi64(reinterpret_cast<__m128i*>(out), _mm_packus_epi16(uv, uv));
}
#endif

}  // namespace

std::size_t SourceBgraToNv12::byte_count() const noexcept {
    const auto pixels = static_cast<std::size_t>(width_) * height_;
    return pixels + pixels / 2;
}

bool SourceBgraToNv12::configure(int width, int height) {
    if (width <= 0 || height <= 0 || width % 2 != 0 || height % 2 != 0
        || static_cast<std::uint64_t>(width) * height * 3 / 2 > (std::numeric_limits<UINT>::max)()) {
        return false;
    }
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
    std::span<std::uint8_t> output
) {
    if (!texture || !byte_count() || output.size() < byte_count() || !ensure_staging(texture)) {
        return false;
    }
    context_->CopyResource(stagingTexture_.Get(), texture);
    D3D11_MAPPED_SUBRESOURCE mapped{};
    if (FAILED(context_->Map(stagingTexture_.Get(), 0, D3D11_MAP_READ, 0, &mapped))) return false;

    const std::size_t width = static_cast<std::size_t>(width_);
    const std::size_t height = static_cast<std::size_t>(height_);
    const auto* source = static_cast<const std::uint8_t*>(mapped.pData);
    auto* yPlane = output.data();
    auto* uvPlane = yPlane + width * height;
    for (std::size_t y = 0; y < height; y += 2) {
        std::size_t x = 0;
#if defined(_M_X64) || defined(__SSE2__)
        const auto* row0 = source + y * mapped.RowPitch;
        for (; x + 8 <= width; x += 8) {
            const auto top = load_channels(row0 + 4 * x);
            const auto bottom = load_channels(row0 + mapped.RowPitch + 4 * x);
            luma(top, yPlane + y * width + x);
            luma(bottom, yPlane + (y + 1) * width + x);
            chroma(top, bottom, uvPlane + (y / 2) * width + x);
        }
#endif
        for (; x < width; x += 2) {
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
