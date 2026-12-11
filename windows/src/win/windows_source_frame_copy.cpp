#include "win/windows_source_frame_copy.hpp"

#ifdef _WIN32

#include <utility>

namespace superconnect {

bool WindowsSourceFrameCopy::copy(
    ID3D11Device* device,
    ID3D11DeviceContext* context,
    ID3D11Texture2D* source,
    std::uint32_t width,
    std::uint32_t height,
    Microsoft::WRL::ComPtr<ID3D11Texture2D>& owned
) const {
    owned.Reset();
    if (device == nullptr || context == nullptr || source == nullptr
        || width == 0 || height == 0) return false;

    D3D11_TEXTURE2D_DESC sourceDescription{};
    source->GetDesc(&sourceDescription);
    if (sourceDescription.Format != DXGI_FORMAT_B8G8R8A8_UNORM
        || sourceDescription.Width < width || sourceDescription.Height < height
        || sourceDescription.MipLevels != 1 || sourceDescription.ArraySize != 1
        || sourceDescription.SampleDesc.Count != 1) return false;

    Microsoft::WRL::ComPtr<ID3D11Device> sourceDevice;
    source->GetDevice(&sourceDevice);
    Microsoft::WRL::ComPtr<IUnknown> sourceIdentity;
    Microsoft::WRL::ComPtr<IUnknown> targetIdentity;
    if (!sourceDevice
        || FAILED(sourceDevice.As(&sourceIdentity))
        || FAILED(device->QueryInterface(IID_PPV_ARGS(&targetIdentity)))
        || sourceIdentity.Get() != targetIdentity.Get()) return false;

    D3D11_TEXTURE2D_DESC copyDescription{};
    copyDescription.Width = width;
    copyDescription.Height = height;
    copyDescription.MipLevels = 1;
    copyDescription.ArraySize = 1;
    copyDescription.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    copyDescription.SampleDesc.Count = 1;
    copyDescription.Usage = D3D11_USAGE_DEFAULT;
    Microsoft::WRL::ComPtr<ID3D11Texture2D> copy;
    if (FAILED(device->CreateTexture2D(&copyDescription, nullptr, &copy))) return false;

    const D3D11_BOX sourceBox{0, 0, 0, width, height, 1};
    context->CopySubresourceRegion(copy.Get(), 0, 0, 0, 0, source, 0, &sourceBox);
    context->Flush();
    if (FAILED(device->GetDeviceRemovedReason())) return false;
    owned = std::move(copy);
    return true;
}

}  // namespace superconnect

#endif
