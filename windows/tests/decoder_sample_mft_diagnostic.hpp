#pragma once
#include <mfapi.h>
#include <mferror.h>
#include <wmcodecdsp.h>
#include <iostream>
#include <cstring>

namespace decoder_sample_replay {
// Diagnostic only: first real AU, same software MFT and product's 60 Hz input type.
// A recommended-type probe is explicitly separate from production replay results.
inline void diagnose_mft(const superconnect::VideoConfig& config, const std::string& bytes) {
    using Microsoft::WRL::ComPtr;
    const auto hr = [](const char* stage, HRESULT value) {
        std::cout << "MFT_DIAGNOSTIC " << stage << " hr=0x" << std::hex
                  << static_cast<std::uint32_t>(value) << std::dec << '\n';
        return SUCCEEDED(value);
    };
    if (!hr("startup", MFStartup(MF_VERSION, MFSTARTUP_LITE))) return;
    struct Shutdown { ~Shutdown() { MFShutdown(); } } shutdown;
    ComPtr<IMFTransform> decoder;
    if (!hr("create", CoCreateInstance(CLSID_CMSH264DecoderMFT, nullptr,
        CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&decoder)))) return;
    ComPtr<IMFAttributes> attributes;
    if (!hr("attributes", decoder->GetAttributes(&attributes))
        || !hr("lowLatency", attributes->SetUINT32(MF_LOW_LATENCY, TRUE))) return;
    ComPtr<IMFMediaType> input;
    if (!hr("createInput", MFCreateMediaType(&input))) return;
    input->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
    input->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_H264);
    MFSetAttributeSize(input.Get(), MF_MT_FRAME_SIZE, config.width, config.height);
    MFSetAttributeRatio(input.Get(), MF_MT_FRAME_RATE, 60, 1);
    MFSetAttributeRatio(input.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
    input->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
    if (!hr("setInput", decoder->SetInputType(0, input.Get(), 0))) return;
    const auto select = [&](bool forceSize) {
        for (DWORD i = 0; i < 64; ++i) {
            ComPtr<IMFMediaType> type;
            const auto result = decoder->GetOutputAvailableType(0, i, &type);
            if (FAILED(result)) { hr("availableType", result); return false; }
            GUID subtype{};
            if (FAILED(type->GetGUID(MF_MT_SUBTYPE, &subtype)) || subtype != MFVideoFormat_NV12) continue;
            UINT32 width = 0, height = 0;
            MFGetAttributeSize(type.Get(), MF_MT_FRAME_SIZE, &width, &height);
            std::cout << "MFT_DIAGNOSTIC recommended=" << width << 'x' << height
                      << " forceConfiguredSize=" << forceSize << '\n';
            if (forceSize) MFSetAttributeSize(type.Get(), MF_MT_FRAME_SIZE, config.width, config.height);
            return hr(forceSize ? "setOutputForced" : "setOutputRecommended",
                      decoder->SetOutputType(0, type.Get(), 0));
        }
        return false;
    };
    if (!select(true)) return;
    hr("BEGIN_STREAMING", decoder->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0));
    hr("START_OF_STREAM", decoder->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0));
    ComPtr<IMFSample> sample;
    ComPtr<IMFMediaBuffer> buffer;
    if (FAILED(MFCreateSample(&sample)) || FAILED(MFCreateMemoryBuffer(static_cast<DWORD>(bytes.size()), &buffer))) return;
    BYTE* data = nullptr;
    if (FAILED(buffer->Lock(&data, nullptr, nullptr))) return;
    std::memcpy(data, bytes.data(), bytes.size());
    buffer->Unlock(); buffer->SetCurrentLength(static_cast<DWORD>(bytes.size()));
    sample->AddBuffer(buffer.Get()); sample->SetSampleTime(0);
    sample->SetSampleDuration(10'000'000 / 60); sample->SetUINT32(MFSampleExtension_CleanPoint, TRUE);
    if (!hr("ProcessInput timestamp=0", decoder->ProcessInput(0, sample.Get(), 0))) return;
    for (unsigned step = 0; step < 4; ++step) {
        MFT_OUTPUT_STREAM_INFO info{};
        if (!hr("outputStreamInfo", decoder->GetOutputStreamInfo(0, &info))) return;
        ComPtr<IMFSample> owned;
        if (!(info.dwFlags & MFT_OUTPUT_STREAM_PROVIDES_SAMPLES)) {
            ComPtr<IMFMediaBuffer> memory;
            const DWORD size = std::max<DWORD>(info.cbSize, config.width * config.height * 3 / 2);
            const auto result = info.cbAlignment > 1
                ? MFCreateAlignedMemoryBuffer(size, info.cbAlignment - 1, &memory)
                : MFCreateMemoryBuffer(size, &memory);
            if (FAILED(result) || FAILED(MFCreateSample(&owned))) return;
            owned->AddBuffer(memory.Get());
        }
        MFT_OUTPUT_DATA_BUFFER output{}; output.pSample = owned.Get(); DWORD status = 0;
        const auto result = decoder->ProcessOutput(0, 1, &output, &status);
        hr("ProcessOutput", result);
        if (output.pEvents) output.pEvents->Release();
        if (result == MF_E_TRANSFORM_STREAM_CHANGE) {
            if (!select(true)) {
                std::cout << "MFT_DIAGNOSTIC production_selection_failed; recommended-type-only probe follows\n";
                if (!select(false)) return;
            }
            continue;
        }
        if (SUCCEEDED(result) && output.pSample) {
            LONGLONG timestamp = -1;
            hr("GetSampleTime", output.pSample->GetSampleTime(&timestamp));
            std::cout << "MFT_DIAGNOSTIC outputTimestamp=" << timestamp << " EOS=0\n";
        }
        if (output.pSample && output.pSample != owned.Get()) output.pSample->Release();
        break;
    }
}
} // namespace decoder_sample_replay
