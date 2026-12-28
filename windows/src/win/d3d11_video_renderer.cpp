#include "win/d3d11_video_renderer.hpp"
#include "presentation/receiver_content_geometry.hpp"

#ifdef _WIN32

#include <d3d10.h>

#include <algorithm>
#include <iterator>

namespace superconnect {
using Microsoft::WRL::ComPtr;

bool D3D11VideoRenderer::initialize(HWND window) {
    reset();
    window_ = window;
    UINT flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_VIDEO_SUPPORT;
#if defined(_DEBUG)
    flags |= D3D11_CREATE_DEVICE_DEBUG;
#endif
    const D3D_FEATURE_LEVEL levels[]{
        D3D_FEATURE_LEVEL_11_1,
        D3D_FEATURE_LEVEL_11_0,
    };
    D3D_FEATURE_LEVEL selected{};
    HRESULT result = D3D11CreateDevice(
        nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, flags,
        levels, static_cast<UINT>(std::size(levels)), D3D11_SDK_VERSION,
        &device_, &selected, &context_
    );
#if defined(_DEBUG)
    if (FAILED(result)) {
        flags &= ~D3D11_CREATE_DEVICE_DEBUG;
        result = D3D11CreateDevice(
            nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, flags,
            levels, static_cast<UINT>(std::size(levels)), D3D11_SDK_VERSION,
            &device_, &selected, &context_
        );
    }
#endif
    if (FAILED(result)
        || FAILED(device_.As(&videoDevice_))
        || FAILED(context_.As(&videoContext_))) {
        reset();
        return false;
    }
    ComPtr<ID3D10Multithread> multithread;
    if (SUCCEEDED(device_.As(&multithread))) {
        multithread->SetMultithreadProtected(TRUE);
    }

    ComPtr<IDXGIDevice> dxgiDevice;
    ComPtr<IDXGIAdapter> adapter;
    ComPtr<IDXGIFactory2> factory;
    if (FAILED(device_.As(&dxgiDevice))
        || FAILED(dxgiDevice->GetAdapter(&adapter))
        || FAILED(adapter->GetParent(IID_PPV_ARGS(&factory)))) {
        reset();
        return false;
    }
    DXGI_SWAP_CHAIN_DESC1 descriptor{};
    descriptor.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    descriptor.SampleDesc.Count = 1;
    descriptor.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    descriptor.BufferCount = 2;
    descriptor.Scaling = DXGI_SCALING_STRETCH;
    descriptor.SwapEffect = DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL;
    descriptor.AlphaMode = DXGI_ALPHA_MODE_IGNORE;
    if (FAILED(factory->CreateSwapChainForHwnd(
            device_.Get(), window_, &descriptor, nullptr, nullptr, &swapChain_))) {
        reset();
        return false;
    }
    factory->MakeWindowAssociation(window_, DXGI_MWA_NO_ALT_ENTER);
    return true;
}

bool D3D11VideoRenderer::configure(int videoWidth, int videoHeight) {
    if (!device_ || videoWidth <= 0 || videoHeight <= 0) return false;
    videoWidth_ = videoWidth;
    videoHeight_ = videoHeight;

    D3D11_TEXTURE2D_DESC texture{};
    texture.Width = static_cast<UINT>(videoWidth_);
    texture.Height = static_cast<UINT>(videoHeight_);
    texture.MipLevels = 1;
    texture.ArraySize = 1;
    texture.Format = DXGI_FORMAT_NV12;
    texture.SampleDesc.Count = 1;
    texture.Usage = D3D11_USAGE_DEFAULT;
    // A video-processor input view explicitly permits BindFlags == 0. This
    // upload texture is not a decoder target or shader resource, so avoid
    // unnecessary capabilities that can reject otherwise valid older GPUs.
    texture.BindFlags = 0;
    inputTexture_.Reset();
    if (FAILED(device_->CreateTexture2D(&texture, nullptr, &inputTexture_))) return false;
    return rebuild_processor();
}

bool D3D11VideoRenderer::rebuild_processor() {
    if (!videoDevice_ || !swapChain_ || videoWidth_ <= 0 || videoHeight_ <= 0) return false;
    RECT client{};
    GetClientRect(window_, &client);
    const UINT outputWidth = static_cast<UINT>(std::max<LONG>(1, client.right - client.left));
    const UINT outputHeight = static_cast<UINT>(std::max<LONG>(1, client.bottom - client.top));

    D3D11_VIDEO_PROCESSOR_CONTENT_DESC content{};
    content.InputFrameFormat = D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE;
    content.InputFrameRate = {60, 1};
    content.InputWidth = static_cast<UINT>(videoWidth_);
    content.InputHeight = static_cast<UINT>(videoHeight_);
    content.OutputFrameRate = {60, 1};
    content.OutputWidth = outputWidth;
    content.OutputHeight = outputHeight;
    content.Usage = D3D11_VIDEO_USAGE_PLAYBACK_NORMAL;
    processorEnumerator_.Reset();
    processor_.Reset();
    appliedRange_.reset();
    if (FAILED(videoDevice_->CreateVideoProcessorEnumerator(&content, &processorEnumerator_))
        || FAILED(videoDevice_->CreateVideoProcessor(processorEnumerator_.Get(), 0, &processor_))) {
        return false;
    }
    // Geometry changes create a new processor. Preserve its matrix and other
    // driver settings, but explicitly target full-range RGB on the swap chain.
    videoContext_->VideoProcessorGetStreamColorSpace(processor_.Get(), 0, &initialStreamSpace_);
    D3D11_VIDEO_PROCESSOR_COLOR_SPACE output{};
    videoContext_->VideoProcessorGetOutputColorSpace(processor_.Get(), &output);
    output.RGB_Range = 0;
    output.Nominal_Range = D3D11_VIDEO_PROCESSOR_NOMINAL_RANGE_0_255;
    videoContext_->VideoProcessorSetOutputColorSpace(processor_.Get(), &output);
    return true;
}

void D3D11VideoRenderer::set_stream_range(Nv12NominalRange range) {
    if (appliedRange_ == range) return;
    auto input = initialStreamSpace_;
    switch (range) {
    case Nv12NominalRange::studio:
        input.Nominal_Range = D3D11_VIDEO_PROCESSOR_NOMINAL_RANGE_16_235;
        break;
    case Nv12NominalRange::full:
        input.Nominal_Range = D3D11_VIDEO_PROCESSOR_NOMINAL_RANGE_0_255;
        break;
    case Nv12NominalRange::driverDefault:
        break;
    }
    videoContext_->VideoProcessorSetStreamColorSpace(processor_.Get(), 0, &input);
    appliedRange_ = range;
}

D3DRenderSubmission D3D11VideoRenderer::present_nv12(
    std::span<const std::uint8_t> nv12, Nv12NominalRange range
) {
    const std::size_t required =
        static_cast<std::size_t>(videoWidth_) * static_cast<std::size_t>(videoHeight_) * 3 / 2;
    if (!inputTexture_ || !processor_ || nv12.size() < required) return {};
    context_->UpdateSubresource(
        inputTexture_.Get(), 0, nullptr, nv12.data(), static_cast<UINT>(videoWidth_), 0
    );
    return present_texture(inputTexture_.Get(), 0, range);
}

D3DRenderSubmission D3D11VideoRenderer::present_texture(
    ID3D11Texture2D* texture,
    UINT subresourceIndex,
    Nv12NominalRange range
) {
    if (texture == nullptr || !processor_ || !processorEnumerator_) return {};
    D3D11_TEXTURE2D_DESC textureDescriptor{};
    texture->GetDesc(&textureDescriptor);
    if (textureDescriptor.Format != DXGI_FORMAT_NV12
        || textureDescriptor.Width < static_cast<UINT>(videoWidth_)
        || textureDescriptor.Height < static_cast<UINT>(videoHeight_)) {
        return {};
    }
    ComPtr<ID3D11Device> textureDevice;
    texture->GetDevice(&textureDevice);
    ComPtr<IUnknown> textureIdentity;
    ComPtr<IUnknown> rendererIdentity;
    if (FAILED(textureDevice.As(&textureIdentity))
        || FAILED(device_.As(&rendererIdentity))
        || textureIdentity.Get() != rendererIdentity.Get()) {
        return {};
    }
    const UINT mipLevels = std::max<UINT>(1, textureDescriptor.MipLevels);
    const UINT mipSlice = subresourceIndex % mipLevels;
    const UINT arraySlice = subresourceIndex / mipLevels;
    if (arraySlice >= textureDescriptor.ArraySize) return {};

    D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC inputDescriptor{};
    inputDescriptor.ViewDimension = D3D11_VPIV_DIMENSION_TEXTURE2D;
    inputDescriptor.Texture2D.MipSlice = mipSlice;
    inputDescriptor.Texture2D.ArraySlice = arraySlice;
    ComPtr<ID3D11VideoProcessorInputView> inputView;
    if (FAILED(videoDevice_->CreateVideoProcessorInputView(
            texture, processorEnumerator_.Get(), &inputDescriptor, &inputView))) {
        return {};
    }

    ComPtr<ID3D11Texture2D> outputTexture;
    if (FAILED(swapChain_->GetBuffer(0, IID_PPV_ARGS(&outputTexture)))) return {};
    D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC outputDescriptor{};
    outputDescriptor.ViewDimension = D3D11_VPOV_DIMENSION_TEXTURE2D;
    outputDescriptor.Texture2D.MipSlice = 0;
    ComPtr<ID3D11VideoProcessorOutputView> outputView;
    if (FAILED(videoDevice_->CreateVideoProcessorOutputView(
            outputTexture.Get(), processorEnumerator_.Get(), &outputDescriptor, &outputView))) {
        return {};
    }

    RECT source{0, 0, videoWidth_, videoHeight_};
    RECT client{};
    GetClientRect(window_, &client);
    const auto content = receiver_content_rect(videoWidth_, videoHeight_, client.right, client.bottom);
    if (content.width <= 0 || content.height <= 0) return {};
    const RECT destination{content.x, content.y, content.x + content.width, content.y + content.height};
    set_stream_range(range);
    videoContext_->VideoProcessorSetStreamFrameFormat(
        processor_.Get(), 0, D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE
    );
    videoContext_->VideoProcessorSetStreamSourceRect(processor_.Get(), 0, TRUE, &source);
    videoContext_->VideoProcessorSetStreamDestRect(processor_.Get(), 0, TRUE, &destination);
    videoContext_->VideoProcessorSetOutputTargetRect(processor_.Get(), TRUE, &client);
    D3D11_VIDEO_PROCESSOR_STREAM stream{};
    stream.Enable = TRUE;
    stream.pInputSurface = inputView.Get();
    if (FAILED(videoContext_->VideoProcessorBlt(
            processor_.Get(), outputView.Get(), 0, 1, &stream))) {
        return {};
    }
    const HRESULT presented = swapChain_->Present(0, DXGI_PRESENT_DO_NOT_WAIT);
    return {
        .renderSubmitted = true,
        .surfaceAccepted = SUCCEEDED(presented) || presented == DXGI_ERROR_WAS_STILL_DRAWING,
        .presentedClientWidth = presented == S_OK ? client.right : 0,
        .presentedClientHeight = presented == S_OK ? client.bottom : 0,
    };
}

void D3D11VideoRenderer::resize() {
    if (!swapChain_) return;
    context_->ClearState();
    if (SUCCEEDED(swapChain_->ResizeBuffers(0, 0, 0, DXGI_FORMAT_UNKNOWN, 0))) {
        rebuild_processor();
    }
}

void D3D11VideoRenderer::reset() {
    appliedRange_.reset();
    initialStreamSpace_ = {};
    processor_.Reset();
    processorEnumerator_.Reset();
    inputTexture_.Reset();
    swapChain_.Reset();
    videoContext_.Reset();
    videoDevice_.Reset();
    // A flip-model HWND cannot own a replacement swap chain until deferred
    // references to the old one are destroyed. This flush is teardown-only.
    if (context_) {
        context_->ClearState();
        context_->Flush();
    }
    context_.Reset();
    device_.Reset();
    videoWidth_ = 0;
    videoHeight_ = 0;
    window_ = nullptr;
}

}  // namespace superconnect

#endif
