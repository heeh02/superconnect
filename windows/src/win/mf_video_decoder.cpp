#include "win/mf_video_decoder.hpp"

#ifdef _WIN32

#include <codecapi.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <wmcodecdsp.h>

#include <algorithm>
#include <cstring>
#include <limits>
#include <utility>

namespace superconnect {
using Microsoft::WRL::ComPtr;

MfVideoDecoder::MfVideoDecoder(
    TextureOutputCallback textureOutput,
    MemoryOutputCallback memoryOutput,
    FrameStageCallback decoderSubmit,
    FrameStageCallback decoderOutput,
    OutputPathCallback outputPath
) : textureOutput_(std::move(textureOutput)),
    memoryOutput_(std::move(memoryOutput)),
    decoderSubmit_(std::move(decoderSubmit)),
    decoderOutput_(std::move(decoderOutput)),
    outputPath_(std::move(outputPath)) {}

MfVideoDecoder::~MfVideoDecoder() {
    reset();
}

bool MfVideoDecoder::configure(const VideoConfig& config, ID3D11Device* device) {
    reset();
    if (config.codec != "h264" || config.width <= 0 || config.height <= 0) return false;
    if (FAILED(MFStartup(MF_VERSION, MFSTARTUP_LITE))) return false;
    mfStarted_ = true;
    if (FAILED(CoCreateInstance(
            CLSID_CMSH264DecoderMFT, nullptr, CLSCTX_INPROC_SERVER,
            IID_PPV_ARGS(&decoder_)))) {
        reset();
        return false;
    }
    ComPtr<IMFAttributes> transformAttributes;
    if (FAILED(decoder_->GetAttributes(&transformAttributes))
        || FAILED(transformAttributes->SetUINT32(MF_LOW_LATENCY, TRUE))) {
        reset();
        return false;
    }
    width_ = config.width;
    height_ = config.height;
    const bool dxgiConfigured = configure_dxgi(device);
    if (!configure_media_types()) {
        if (!dxgiConfigured) {
            reset();
            return false;
        }
        disable_dxgi();
        if (!configure_media_types()) {
            reset();
            return false;
        }
    }
    decoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
    decoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);
    return true;
}

bool MfVideoDecoder::configure_media_types() {
    ComPtr<IMFMediaType> input;
    if (FAILED(MFCreateMediaType(&input))
        || FAILED(input->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video))
        || FAILED(input->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_H264))
        || FAILED(MFSetAttributeSize(input.Get(), MF_MT_FRAME_SIZE, width_, height_))
        || FAILED(MFSetAttributeRatio(input.Get(), MF_MT_FRAME_RATE, 60, 1))
        || FAILED(MFSetAttributeRatio(input.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1))
        || FAILED(input->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive))
        || FAILED(decoder_->SetInputType(0, input.Get(), 0))) {
        return false;
    }
    return select_nv12_output();
}

bool MfVideoDecoder::configure_dxgi(ID3D11Device* device) {
    if (!decoder_ || device == nullptr) return false;
    ComPtr<IMFAttributes> attributes;
    UINT32 d3dAware = FALSE;
    if (FAILED(decoder_->GetAttributes(&attributes))) return false;
    if (FAILED(attributes->GetUINT32(MF_SA_D3D11_AWARE, &d3dAware))
        || d3dAware == FALSE) return false;
    attributes->SetUINT32(CODECAPI_AVDecVideoAcceleration_H264, TRUE);
    ComPtr<IMFAttributes> outputAttributes;
    if (SUCCEEDED(decoder_->GetOutputStreamAttributes(0, &outputAttributes))) {
        // The decoder always adds D3D11_BIND_DECODER. No additional binding is
        // needed for an ID3D11VideoProcessorInputView, so keep the surface optimal.
        outputAttributes->SetUINT32(MF_SA_D3D11_BINDFLAGS, 0);
    }
    ComPtr<IMFDXGIDeviceManager> manager;
    UINT token = 0;
    if (FAILED(MFCreateDXGIDeviceManager(&token, &manager))
        || FAILED(manager->ResetDevice(device, token))
        || FAILED(decoder_->ProcessMessage(
            MFT_MESSAGE_SET_D3D_MANAGER,
            reinterpret_cast<ULONG_PTR>(manager.Get())
        ))) {
        return false;
    }
    dxgiResetToken_ = token;
    dxgiManager_ = std::move(manager);
    return true;
}

void MfVideoDecoder::disable_dxgi() {
    if (!decoder_ || !dxgiManager_) return;
    decoder_->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, 0);
    decoder_->SetOutputType(0, nullptr, 0);
    decoder_->SetInputType(0, nullptr, 0);
    ComPtr<IMFAttributes> attributes;
    if (SUCCEEDED(decoder_->GetAttributes(&attributes))) {
        attributes->SetUINT32(CODECAPI_AVDecVideoAcceleration_H264, FALSE);
    }
    dxgiManager_.Reset();
    dxgiResetToken_ = 0;
}

bool MfVideoDecoder::select_nv12_output() {
    for (DWORD index = 0;; ++index) {
        ComPtr<IMFMediaType> type;
        const HRESULT result = decoder_->GetOutputAvailableType(0, index, &type);
        if (result == MF_E_NO_MORE_TYPES) break;
        if (FAILED(result)) return false;
        GUID subtype{};
        if (SUCCEEDED(type->GetGUID(MF_MT_SUBTYPE, &subtype)) && subtype == MFVideoFormat_NV12) {
            UINT32 codedWidth = 0, codedHeight = 0;
            if (FAILED(MFGetAttributeSize(type.Get(), MF_MT_FRAME_SIZE, &codedWidth, &codedHeight))
                || codedWidth < static_cast<UINT32>(width_)
                || codedHeight < static_cast<UINT32>(height_)
                || codedWidth > 16384 || codedHeight > 16384
                || ((codedWidth | codedHeight | width_ | height_) & 1) != 0) return false;
            // The renderer consumes a top-left visible rectangle. Preserve MFT's coded
            // allocation and validate any declared aperture instead of stretching padding.
            for (const auto& key : {MF_MT_MINIMUM_DISPLAY_APERTURE, MF_MT_GEOMETRIC_APERTURE}) {
                UINT32 size = 0;
                const HRESULT present = type->GetBlobSize(key, &size);
                if (present == MF_E_ATTRIBUTENOTFOUND) continue;
                MFVideoArea area{};
                if (FAILED(present) || size != sizeof(area)
                    || FAILED(type->GetBlob(key, reinterpret_cast<UINT8*>(&area), sizeof(area), nullptr))
                    || area.OffsetX.value != 0 || area.OffsetX.fract != 0
                    || area.OffsetY.value != 0 || area.OffsetY.fract != 0
                    || area.Area.cx != width_ || area.Area.cy != height_) return false;
            }
            UINT32 strideValue = 0;
            LONG stride = 0;
            if (SUCCEEDED(type->GetUINT32(MF_MT_DEFAULT_STRIDE, &strideValue))) {
                stride = static_cast<LONG>(strideValue);
            } else if (FAILED(MFGetStrideForBitmapInfoHeader(MFVideoFormat_NV12.Data1, codedWidth, &stride))) {
                return false;
            }
            if (stride < static_cast<LONG>(codedWidth) || stride > 65536
                || FAILED(decoder_->SetOutputType(0, type.Get(), 0))) return false;
            codedWidth_ = codedWidth;
            codedHeight_ = codedHeight;
            outputStride_ = stride;
            ComPtr<IMFMediaType> selected;
            if (FAILED(decoder_->GetOutputCurrentType(0, &selected))) selected.Reset();
            outputRange_ = nv12_media_range(*type.Get(), selected.Get());
            return true;
        }
    }
    return false;
}

bool MfVideoDecoder::submit(
    std::span<const std::uint8_t> annexB,
    bool keyframe,
    const DecoderFrameFact& fact
) {
    if (!decoder_ || annexB.empty() || fact.generation == 0
        || annexB.size() > std::numeric_limits<DWORD>::max()) {
        return false;
    }
    ComPtr<IMFMediaBuffer> buffer;
    ComPtr<IMFSample> sample;
    if (FAILED(MFCreateMemoryBuffer(static_cast<DWORD>(annexB.size()), &buffer))
        || FAILED(MFCreateSample(&sample))) return false;
    BYTE* destination = nullptr;
    DWORD capacity = 0;
    if (FAILED(buffer->Lock(&destination, &capacity, nullptr))) return false;
    if (capacity < annexB.size()) {
        buffer->Unlock();
        return false;
    }
    std::memcpy(destination, annexB.data(), annexB.size());
    if (FAILED(buffer->Unlock())
        || FAILED(buffer->SetCurrentLength(static_cast<DWORD>(annexB.size())))
        || FAILED(sample->AddBuffer(buffer.Get()))) {
        return false;
    }
    const LONGLONG timestamp = nextTimestamp_;
    constexpr LONGLONG kFrameDuration = 10'000'000 / 60;
    if (timestamp > std::numeric_limits<LONGLONG>::max() - kFrameDuration
        || FAILED(sample->SetSampleTime(timestamp))
        || FAILED(sample->SetSampleDuration(kFrameDuration))
        || (keyframe && FAILED(sample->SetUINT32(MFSampleExtension_CleanPoint, TRUE)))) {
        return false;
    }
    nextTimestamp_ += kFrameDuration;
    if (pendingFrames_.contains(timestamp)) return false;

    const HRESULT inputResult = decoder_->ProcessInput(0, sample.Get(), 0);
    HRESULT accepted = inputResult;
    if (inputResult == MF_E_NOTACCEPTING) {
        if (!drain()) return false;
        accepted = decoder_->ProcessInput(0, sample.Get(), 0);
    }
    if (FAILED(accepted)) {
        return false;
    }
    pendingFrames_.emplace(timestamp, fact);
    if (decoderSubmit_) decoderSubmit_(fact);
    return drain();
}

ComPtr<IMFSample> MfVideoDecoder::make_output_sample() const {
    MFT_OUTPUT_STREAM_INFO info{};
    if (FAILED(decoder_->GetOutputStreamInfo(0, &info))
        || (info.dwFlags & MFT_OUTPUT_STREAM_PROVIDES_SAMPLES) != 0) {
        return nullptr;
    }
    ComPtr<IMFSample> sample;
    ComPtr<IMFMediaBuffer> buffer;
    const DWORD size = std::max<DWORD>(
        info.cbSize, static_cast<DWORD>(static_cast<std::size_t>(outputStride_) * codedHeight_ * 3 / 2)
    );
    HRESULT result = info.cbAlignment > 1
        ? MFCreateAlignedMemoryBuffer(size, info.cbAlignment - 1, &buffer)
        : MFCreateMemoryBuffer(size, &buffer);
    if (FAILED(result) || FAILED(MFCreateSample(&sample))
        || FAILED(sample->AddBuffer(buffer.Get()))) {
        return nullptr;
    }
    return sample;
}

bool MfVideoDecoder::drain() {
    while (decoder_) {
        ComPtr<IMFSample> owned = make_output_sample();
        MFT_OUTPUT_DATA_BUFFER output{};
        output.dwStreamID = 0;
        output.pSample = owned.Get();
        DWORD status = 0;
        const HRESULT result = decoder_->ProcessOutput(0, 1, &output, &status);
        if (output.pEvents) output.pEvents->Release();
        if (result == MF_E_TRANSFORM_NEED_MORE_INPUT) return true;
        if (result == MF_E_TRANSFORM_STREAM_CHANGE) {
            if (!select_nv12_output()) return false;
            continue;
        }
        if (FAILED(result) || output.pSample == nullptr) return false;
        ComPtr<IMFSample> produced;
        if (output.pSample == owned.Get()) {
            produced = owned;
        } else {
            // MFT_OUTPUT_STREAM_PROVIDES_SAMPLES transfers the returned reference
            // to the caller. Attach it so every hardware output sample is released.
            produced.Attach(output.pSample);
        }
        if (!deliver_output(produced.Get())) return false;
    }
    return false;
}

bool MfVideoDecoder::deliver_output(IMFSample* sample) {
    LONGLONG timestamp = 0;
    if (sample == nullptr || FAILED(sample->GetSampleTime(&timestamp))) return false;
    const auto found = pendingFrames_.find(timestamp);
    if (found == pendingFrames_.end()) return false;
    DecoderFrameFact fact = found->second;
    fact.nominalRange = outputRange_;
    pendingFrames_.erase(found);
    if (decoderOutput_) decoderOutput_(fact);

    ComPtr<IMFMediaBuffer> buffer;
    ComPtr<IMFDXGIBuffer> dxgiBuffer;
    if (sample != nullptr
        && SUCCEEDED(sample->GetBufferByIndex(0, &buffer))
        && SUCCEEDED(buffer.As(&dxgiBuffer))) {
        ComPtr<ID3D11Texture2D> texture;
        UINT subresource = 0;
        if (SUCCEEDED(dxgiBuffer->GetResource(IID_PPV_ARGS(&texture)))
            && SUCCEEDED(dxgiBuffer->GetSubresourceIndex(&subresource))
            && textureOutput_) {
            D3D11_TEXTURE2D_DESC description{};
            texture->GetDesc(&description);
            if (description.Format == DXGI_FORMAT_NV12
                && description.Width >= codedWidth_ && description.Height >= codedHeight_
                && textureOutput_(texture.Get(), subresource, fact)) {
                report_output_path(true, fact);
                return true;
            }
        }
    }
    const bool copied = copy_nv12(sample, fact);
    if (copied) report_output_path(false, fact);
    return copied;
}

bool MfVideoDecoder::copy_nv12(IMFSample* sample, const DecoderFrameFact& fact) {
    ComPtr<IMFMediaBuffer> buffer;
    if (FAILED(sample->ConvertToContiguousBuffer(&buffer))) return false;
    const std::size_t rowBytes = static_cast<std::size_t>(width_);
    std::vector<std::uint8_t> tight(rowBytes * static_cast<std::size_t>(height_) * 3 / 2);

    const auto copyPlanes = [&](const BYTE* scanline, LONG pitch, const BYTE* start, DWORD length) {
        if (pitch < static_cast<LONG>(codedWidth_) || !scanline || !start) return false;
        const auto address = reinterpret_cast<std::uintptr_t>(scanline);
        const auto base = reinterpret_cast<std::uintptr_t>(start);
        if (address < base || address - base > length) return false;
        const auto stride = static_cast<std::size_t>(pitch);
        const auto uvOffset = stride * codedHeight_;
        const auto needed = uvOffset + stride * (height_ / 2 - 1) + rowBytes;
        if (needed > length - (address - base)) return false;
        for (int row = 0; row < height_; ++row)
            std::memcpy(tight.data() + rowBytes * row, scanline + stride * row, rowBytes);
        for (int row = 0; row < height_ / 2; ++row)
            std::memcpy(tight.data() + rowBytes * (height_ + row),
                        scanline + uvOffset + stride * row, rowBytes);
        return true;
    };
    ComPtr<IMF2DBuffer2> twoDimensional;
    if (SUCCEEDED(buffer.As(&twoDimensional))) {
        BYTE* scanline = nullptr;
        LONG pitch = 0;
        BYTE* start = nullptr;
        DWORD length = 0;
        if (FAILED(twoDimensional->Lock2DSize(MF2DBuffer_LockFlags_Read, &scanline, &pitch,
                                             &start, &length))) return false;
        const bool copied = copyPlanes(scanline, pitch, start, length);
        twoDimensional->Unlock2D();
        if (!copied) return false;
    } else {
        BYTE* source = nullptr;
        DWORD length = 0;
        if (FAILED(buffer->Lock(&source, nullptr, &length))) return false;
        const bool copied = copyPlanes(source, outputStride_, source, length);
        buffer->Unlock();
        if (!copied) return false;
    }
    return memoryOutput_ && memoryOutput_(std::move(tight), fact);
}

void MfVideoDecoder::report_output_path(
    bool zeroCopy,
    const DecoderFrameFact& fact
) {
    if (lastOutputWasZeroCopy_ == zeroCopy) return;
    lastOutputWasZeroCopy_ = zeroCopy;
    if (outputPath_) outputPath_(zeroCopy, fact);
}

void MfVideoDecoder::reset() {
    if (decoder_) {
        decoder_->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
        decoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0);
        disable_dxgi();
        decoder_.Reset();
    }
    dxgiManager_.Reset();
    dxgiResetToken_ = 0;
    width_ = 0;
    height_ = 0;
    codedWidth_ = codedHeight_ = 0;
    outputStride_ = 0;
    outputRange_ = Nv12NominalRange::studio;
    nextTimestamp_ = 0;
    pendingFrames_.clear();
    lastOutputWasZeroCopy_.reset();
    if (mfStarted_) {
        MFShutdown();
        mfStarted_ = false;
    }
}

}  // namespace superconnect

#endif
