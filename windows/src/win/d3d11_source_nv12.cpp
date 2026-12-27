#include "win/d3d11_source_nv12.hpp"

#ifdef _WIN32

#include <d3d10.h>
#include <dxgi1_2.h>
#include <mfapi.h>
#include <mferror.h>

namespace superconnect {
using Microsoft::WRL::ComPtr;

HRESULT D3D11SourceNv12::configure(ID3D11Texture2D* source, UINT width, UINT height,
                                  UINT rateNumerator, UINT rateDenominator) {
    if (!source || !width || !height || (width & 1) || (height & 1) || width > 16384 ||
        height > 16384 || !rateNumerator || !rateDenominator) return E_INVALIDARG;

    source->GetDevice(&device_);
    ComPtr<IDXGIDevice> dxgi;
    ComPtr<IDXGIAdapter> adapter;
    ComPtr<ID3D10Multithread> threads;
    DXGI_ADAPTER_DESC desc{};
    if (!device_ || FAILED(device_.As(&threads)) || !threads->GetMultithreadProtected()
        || FAILED(device_.As(&dxgi)) || FAILED(dxgi->GetAdapter(&adapter))
        || FAILED(adapter->GetDesc(&desc))) return DXGI_ERROR_UNSUPPORTED;
    adapter_ = desc.AdapterLuid;

    ComPtr<ID3D11DeviceContext> context;
    device_->GetImmediateContext(&context);
    if (!context || FAILED(context.As(&context_)) || FAILED(device_.As(&video_)))
        return DXGI_ERROR_UNSUPPORTED;

    D3D11_VIDEO_PROCESSOR_CONTENT_DESC content{};
    content.InputFrameFormat = D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE;
    content.InputFrameRate = content.OutputFrameRate = {rateNumerator, rateDenominator};
    content.InputWidth = content.OutputWidth = width;
    content.InputHeight = content.OutputHeight = height;
    content.Usage = D3D11_VIDEO_USAGE_PLAYBACK_NORMAL;
    UINT inputFormats = 0, outputFormats = 0;
    if (FAILED(video_->CreateVideoProcessorEnumerator(&content, &enumerator_))
        || FAILED(enumerator_->CheckVideoProcessorFormat(DXGI_FORMAT_B8G8R8A8_UNORM, &inputFormats))
        || !(inputFormats & D3D11_VIDEO_PROCESSOR_FORMAT_SUPPORT_INPUT)
        || FAILED(enumerator_->CheckVideoProcessorFormat(DXGI_FORMAT_NV12, &outputFormats))
        || !(outputFormats & D3D11_VIDEO_PROCESSOR_FORMAT_SUPPORT_OUTPUT)
        || FAILED(video_->CreateVideoProcessor(enumerator_.Get(), 0, &processor_)))
        return DXGI_ERROR_UNSUPPORTED;

    const RECT bounds{0, 0, static_cast<LONG>(width), static_cast<LONG>(height)};
    context_->VideoProcessorSetStreamFrameFormat(processor_.Get(), 0, D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE);
    context_->VideoProcessorSetStreamAutoProcessingMode(processor_.Get(), 0, FALSE);
    context_->VideoProcessorSetStreamSourceRect(processor_.Get(), 0, TRUE, &bounds);
    context_->VideoProcessorSetStreamDestRect(processor_.Get(), 0, TRUE, &bounds);
    context_->VideoProcessorSetOutputTargetRect(processor_.Get(), TRUE, &bounds);

    // WGC supplies full-range RGB. Encode studio-range Rec.709 NV12.
    D3D11_VIDEO_PROCESSOR_COLOR_SPACE rgb{}, yuv{};
    rgb.RGB_Range = 0;
    yuv.YCbCr_Matrix = 1;
    yuv.Nominal_Range = D3D11_VIDEO_PROCESSOR_NOMINAL_RANGE_16_235;
    context_->VideoProcessorSetStreamColorSpace(processor_.Get(), 0, &rgb);
    context_->VideoProcessorSetOutputColorSpace(processor_.Get(), &yuv);
    output_.Width = width;
    output_.Height = height;
    output_.MipLevels = output_.ArraySize = output_.SampleDesc.Count = 1;
    output_.Format = DXGI_FORMAT_NV12;
    output_.Usage = D3D11_USAGE_DEFAULT;
    output_.BindFlags = D3D11_BIND_RENDER_TARGET;
    return S_OK;
}

HRESULT D3D11SourceNv12::convert(ID3D11Texture2D* source, IMFSample* sample) {
    if (!source || !sample || !processor_) return E_INVALIDARG;
    ComPtr<ID3D11Device> device;
    source->GetDevice(&device);
    D3D11_TEXTURE2D_DESC desc{};
    source->GetDesc(&desc);
    if (device.Get() != device_.Get() || desc.Width != output_.Width || desc.Height != output_.Height
        || desc.Format != DXGI_FORMAT_B8G8R8A8_UNORM || desc.ArraySize != 1 || desc.MipLevels != 1
        || desc.SampleDesc.Count != 1) return MF_E_INVALIDMEDIATYPE;
    D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC inDesc{};
    inDesc.ViewDimension = D3D11_VPIV_DIMENSION_TEXTURE2D;
    D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC outDesc{};
    outDesc.ViewDimension = D3D11_VPOV_DIMENSION_TEXTURE2D;
    ComPtr<ID3D11Texture2D> nv12;
    ComPtr<ID3D11VideoProcessorInputView> input;
    ComPtr<ID3D11VideoProcessorOutputView> output;
    HRESULT hr = video_->CreateVideoProcessorInputView(source, enumerator_.Get(), &inDesc, &input);
    if (FAILED(hr)) return hr;
    if (FAILED(hr = device_->CreateTexture2D(&output_, nullptr, &nv12))) return hr;
    if (FAILED(hr = video_->CreateVideoProcessorOutputView(nv12.Get(), enumerator_.Get(),
                                                           &outDesc, &output))) return hr;
    D3D11_VIDEO_PROCESSOR_STREAM stream{};
    stream.Enable = TRUE;
    stream.pInputSurface = input.Get();
    if (FAILED(hr = context_->VideoProcessorBlt(processor_.Get(), output.Get(), frame_++, 1, &stream)))
        return hr;
    ComPtr<IMFMediaBuffer> buffer;
    if (FAILED(hr = MFCreateDXGISurfaceBuffer(__uuidof(ID3D11Texture2D), nv12.Get(), 0,
                                              FALSE, &buffer))) return hr;
    if (FAILED(hr = buffer->SetCurrentLength(output_.Width * output_.Height * 3 / 2))) return hr;
    return sample->AddBuffer(buffer.Get());
}

}  // namespace superconnect
#endif
