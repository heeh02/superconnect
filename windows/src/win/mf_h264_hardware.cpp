#include "win/mf_h264_hardware.hpp"

#ifdef _WIN32

#include "win/d3d11_source_nv12.hpp"
#include "win/h264_annex_b.hpp"
#include "win/mf_h264_hardware_events.hpp"

#include <codecapi.h>
#include <mfapi.h>
#include <mferror.h>
#include <wmcodecdsp.h>

#include <algorithm>
#include <chrono>
#include <utility>

namespace superconnect {
namespace {
using Microsoft::WRL::ComPtr;
using Path = MfH264EncoderReport::Path;
using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;
constexpr DWORD maxPayload = 16U * 1024 * 1024;
constexpr unsigned maxInputCredits = 32;

struct Activations {
    IMFActivate** items = nullptr;
    UINT32 count = 0;
    ~Activations() {
        for (UINT32 i = 0; i < count; ++i) items[i]->Release();
        CoTaskMemFree(items);
    }
};

HRESULT set_control(ICodecAPI* api, const GUID& key, ULONG value) {
    VARIANT setting{};
    setting.vt = VT_UI4;
    setting.ulVal = value;
    return api->SetValue(&key, &setting);
}

HRESULT type_for(const MfH264SourceEncoderConfig& config, bool compressed, IMFMediaType* type) {
    if (FAILED(type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video))
        || FAILED(type->SetGUID(MF_MT_SUBTYPE, compressed ? MFVideoFormat_H264 : MFVideoFormat_NV12))
        || FAILED(MFSetAttributeSize(type, MF_MT_FRAME_SIZE, config.width, config.height))
        || FAILED(MFSetAttributeRatio(type, MF_MT_FRAME_RATE,
                                       config.frameRateNumerator, config.frameRateDenominator))
        || FAILED(MFSetAttributeRatio(type, MF_MT_PIXEL_ASPECT_RATIO, 1, 1))
        || FAILED(type->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive)))
        return MF_E_INVALIDMEDIATYPE;
    type->SetUINT32(MF_MT_YUV_MATRIX, MFVideoTransferMatrix_BT709);
    type->SetUINT32(MF_MT_VIDEO_NOMINAL_RANGE, MFNominalRange_16_235);
    if (!compressed) return type->SetUINT32(MF_MT_ALL_SAMPLES_INDEPENDENT, TRUE);
    if (FAILED(type->SetUINT32(MF_MT_AVG_BITRATE, config.bitrate))) return MF_E_INVALIDMEDIATYPE;
    return type->SetUINT32(MF_MT_MPEG2_PROFILE, eAVEncH264VProfile_Base);
}

// Some transforms publish their sequence attributes only after starting, or
// carry the SPS/PPS directly in the IDR. Do not reject them during negotiation.
HRESULT complete_keyframe(IMFTransform* encoder, std::vector<std::uint8_t>& bytes) {
    if (h264::has_parameter_sets_before_idr(bytes)) return S_OK;
    ComPtr<IMFMediaType> output;
    UINT32 size = 0, actual = 0;
    if (FAILED(encoder->GetOutputCurrentType(0, &output))
        || FAILED(output->GetBlobSize(MF_MT_MPEG_SEQUENCE_HEADER, &size))
        || size == 0 || size > 65536) return MF_E_INVALIDMEDIATYPE;
    std::vector<std::uint8_t> sequence(size);
    if (FAILED(output->GetBlob(MF_MT_MPEG_SEQUENCE_HEADER, sequence.data(), size, &actual))
        || actual > size) return MF_E_INVALIDMEDIATYPE;
    auto header = h264::to_annex_b(std::span(sequence.data(), actual), true);
    if (!header || header->size() > maxPayload - bytes.size()) return MF_E_INVALIDMEDIATYPE;
    bytes.insert(bytes.begin(), header->begin(), header->end());
    return h264::has_parameter_sets_before_idr(bytes) ? S_OK : MF_E_INVALIDMEDIATYPE;
}
}  // namespace

struct MfH264HardwareEncoder::Impl {
    MfH264SourceEncoderConfig config;
    D3D11SourceNv12 converter;
    ComPtr<IMFActivate> activation;
    ComPtr<IMFTransform> encoder;
    ComPtr<ICodecAPI> controls;
    ComPtr<IMFMediaEventGenerator> events;
    ComPtr<IMFDXGIDeviceManager> manager;
    std::wstring name;
    const char* stage = "initial";
    unsigned inputCredits = 0;
    bool active = false;

    explicit Impl(const MfH264SourceEncoderConfig& requested) : config(requested) {}

    void report(Path path, HRESULT result) const noexcept {
        if (!config.onEncoderPath) return;
        try { config.onEncoderPath({path, name, converter.adapter(), stage, result}); }
        catch (...) { /* Diagnostics cannot break encoder ownership. */ }
    }

    HRESULT select(ID3D11Texture2D* input) {
        stage = "video-processor";
        HRESULT hr = converter.configure(input, config.width, config.height,
                                         config.frameRateNumerator, config.frameRateDenominator);
        if (FAILED(hr)) return hr;
        const auto luid = converter.adapter();
        const MFT_REGISTER_TYPE_INFO in{MFMediaType_Video, MFVideoFormat_NV12};
        const MFT_REGISTER_TYPE_INFO out{MFMediaType_Video, MFVideoFormat_H264};
        ComPtr<IMFAttributes> filter;
        stage = "enumerate";
        if (FAILED(hr = MFCreateAttributes(&filter, 1))) return hr;
        if (FAILED(hr = filter->SetBlob(MFT_ENUM_ADAPTER_LUID,
                                        reinterpret_cast<const BYTE*>(&luid), sizeof(luid)))) return hr;
        Activations candidates;
        hr = MFTEnum2(MFT_CATEGORY_VIDEO_ENCODER, MFT_ENUM_FLAG_HARDWARE | MFT_ENUM_FLAG_SORTANDFILTER,
                      &in, &out, filter.Get(), &candidates.items, &candidates.count);
        if (FAILED(hr)) return hr;
        stage = "activate";
        for (UINT32 i = 0; i < candidates.count; ++i) {
            auto* item = candidates.items[i];
            UINT32 urlSize = 0;
            if (FAILED(item->GetStringLength(MFT_ENUM_HARDWARE_URL_Attribute, &urlSize))
                || !urlSize || FAILED(item->ActivateObject(IID_PPV_ARGS(&encoder)))) continue;
            activation = item;
            wchar_t label[256]{};
            if (SUCCEEDED(item->GetString(MFT_FRIENDLY_NAME_Attribute, label, 256, nullptr)))
                name = label;
            return S_OK;
        }
        return MF_E_TOPO_CODEC_NOT_FOUND;
    }

    HRESULT configure(ID3D11Texture2D* input) {
        HRESULT hr = select(input);
        if (FAILED(hr)) return hr;
        stage = "async-unlock";
        ComPtr<IMFAttributes> attrs;
        if (FAILED(hr = encoder->GetAttributes(&attrs))) return hr;
        if (!MFGetAttributeUINT32(attrs.Get(), MF_TRANSFORM_ASYNC, FALSE)
            || !MFGetAttributeUINT32(attrs.Get(), MF_SA_D3D11_AWARE, FALSE)) return E_NOINTERFACE;
        if (FAILED(hr = attrs->SetUINT32(MF_TRANSFORM_ASYNC_UNLOCK, TRUE))) return hr;
        if (FAILED(hr = encoder.As(&events)) || FAILED(hr = encoder.As(&controls))) return hr;
        attrs->SetUINT32(MF_LOW_LATENCY, TRUE);
        stage = "device-manager";
        UINT token = 0;
        if (FAILED(hr = MFCreateDXGIDeviceManager(&token, &manager))
            || FAILED(hr = manager->ResetDevice(converter.device(), token))
            || FAILED(hr = encoder->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER,
                        reinterpret_cast<ULONG_PTR>(manager.Get())))) return hr;
        VARIANT enabled{};
        enabled.vt = VT_BOOL;
        enabled.boolVal = VARIANT_TRUE;
        controls->SetValue(&CODECAPI_AVLowLatencyMode, &enabled);
        set_control(controls.Get(), CODECAPI_AVEncMPVDefaultBPictureCount, 0);
        set_control(controls.Get(), CODECAPI_AVEncCommonRateControlMode, eAVEncCommonRateControlMode_CBR);
        set_control(controls.Get(), CODECAPI_AVEncCommonMeanBitRate, config.bitrate);
        ComPtr<IMFMediaType> out, in;
        stage = "output-type";
        if (FAILED(hr = MFCreateMediaType(&out)) || FAILED(hr = type_for(config, true, out.Get()))
            || FAILED(hr = encoder->SetOutputType(0, out.Get(), 0))) return hr;
        stage = "input-type";
        if (FAILED(hr = MFCreateMediaType(&in)) || FAILED(hr = type_for(config, false, in.Get()))
            || FAILED(hr = encoder->SetInputType(0, in.Get(), 0))) return hr;
        stage = "stream-start";
        if (FAILED(hr = encoder->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0))) return hr;
        return encoder->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);
    }

    HRESULT wait_for(MediaEventType desired, Clock::time_point deadline, std::stop_token stop) {
        // NeedInput may arrive before the result of the last ProcessInput.
        // Keep the credit without queuing another raw frame behind it.
        for (unsigned n = 0; n < 64; ++n) {
            MediaEventType type = MEUnknown;
            const HRESULT hr = MfEncoderEventTicket::next(events.Get(), deadline, stop, type);
            if (FAILED(hr)) return hr;
            if (type == METransformNeedInput) {
                if (++inputCredits > maxInputCredits) return MF_E_NOTACCEPTING;
            } else if (type != desired && (type == METransformHaveOutput
                       || type == METransformDrainComplete || type == MEError)) {
                return E_UNEXPECTED;
            }
            if (type == desired) return S_OK;
        }
        return E_UNEXPECTED;
    }

    HRESULT read_output(MfH264EncodedFrame& frame, bool forceKeyframe) {
        MFT_OUTPUT_STREAM_INFO info{};
        HRESULT hr = encoder->GetOutputStreamInfo(0, &info);
        if (FAILED(hr)) return hr;
        ComPtr<IMFSample> owned;
        if (!(info.dwFlags & MFT_OUTPUT_STREAM_PROVIDES_SAMPLES)) {
            if (info.cbSize > maxPayload) return MF_E_BUFFERTOOSMALL;
            const DWORD size = std::max<DWORD>(info.cbSize,
                static_cast<DWORD>(config.width) * config.height * 3 / 2);
            if (size > maxPayload) return MF_E_BUFFERTOOSMALL;
            ComPtr<IMFMediaBuffer> bytes;
            if (FAILED(hr = MFCreateMemoryBuffer(size, &bytes))
                || FAILED(hr = MFCreateSample(&owned))
                || FAILED(hr = owned->AddBuffer(bytes.Get()))) return hr;
        }
        MFT_OUTPUT_DATA_BUFFER output{};
        output.pSample = owned.Get();
        DWORD status = 0;
        hr = encoder->ProcessOutput(0, 1, &output, &status);
        if (output.pEvents) output.pEvents->Release();
        if (output.pSample != owned.Get()) owned.Attach(output.pSample);
        if (FAILED(hr)) return hr;
        if (!owned || (output.dwStatus & MFT_OUTPUT_DATA_BUFFER_INCOMPLETE)) return E_UNEXPECTED;
        stage = "timestamp";
        LONGLONG timestamp = 0;
        if (FAILED(hr = owned->GetSampleTime(&timestamp))) return hr;
        if (timestamp != frame.timestamp100ns) return MF_E_INVALID_TIMESTAMP;
        stage = "access-unit";
        ComPtr<IMFMediaBuffer> bytes;
        if (FAILED(hr = owned->ConvertToContiguousBuffer(&bytes))) return hr;
        BYTE* data = nullptr;
        DWORD size = 0;
        if (FAILED(hr = bytes->Lock(&data, nullptr, &size))) return hr;
        struct Unlock { IMFMediaBuffer* buffer; ~Unlock() { buffer->Unlock(); } } unlock{bytes.Get()};
        if (!data || !size || size > maxPayload) return E_UNEXPECTED;
        auto payload = h264::to_annex_b(std::span(data, size), false);
        if (!payload || payload->size() > maxPayload) return MF_E_INVALIDMEDIATYPE;
        frame.keyframe = h264::contains_nal_type(*payload, 5);
        if (!frame.keyframe && (forceKeyframe || !h264::contains_nal_type(*payload, 1)))
            return MF_E_INVALIDMEDIATYPE;
        if (frame.keyframe) {
            stage = "parameter-sets";
            if (FAILED(hr = complete_keyframe(encoder.Get(), *payload))) return hr;
        }
        frame.annexB = std::move(*payload);
        return S_OK;
    }

    HRESULT process(ID3D11Texture2D* texture, bool forceKeyframe, std::stop_token stop,
                    MfH264EncodedFrame& frame) {
        HRESULT hr = S_OK;
        if (!encoder && FAILED(hr = configure(texture))) return hr;
        const auto deadline = Clock::now() + (active ? 350ms : 1200ms);
        stage = "need-input";
        // Once active, finish the one admitted frame within its existing
        // deadline. Retiring a pending event ticket cannot race a new drain
        // request against a still-pending BeginGetEvent on this transform.
        const auto token = active ? std::stop_token{} : stop;
        if (!inputCredits && FAILED(hr = wait_for(METransformNeedInput, deadline, token))) return hr;
        if (token.stop_requested()) return E_ABORT;
        stage = "gpu-conversion";
        ComPtr<IMFSample> sample;
        const auto duration = 10'000'000LL * config.frameRateDenominator / config.frameRateNumerator;
        if (FAILED(hr = MFCreateSample(&sample))
            || FAILED(hr = converter.convert(texture, sample.Get()))
            || FAILED(hr = sample->SetSampleTime(frame.timestamp100ns))
            || FAILED(hr = sample->SetSampleDuration(duration))) return hr;
        if (forceKeyframe) {
            stage = "force-idr";
            if (FAILED(hr = set_control(controls.Get(), CODECAPI_AVEncVideoForceKeyFrame, 1))) return hr;
        }
        stage = "submit";
        if (FAILED(hr = encoder->ProcessInput(0, sample.Get(), 0))) return hr;
        --inputCredits;
        stage = "have-output";
        if (FAILED(hr = wait_for(METransformHaveOutput, deadline, token))) return hr;
        stage = "output";
        if (FAILED(hr = read_output(frame, forceKeyframe))) return hr;
        if (!active) {
            active = true;
            stage = "encoded";
            report(Path::hardware, S_OK);
        }
        return S_OK;
    }

    bool close(bool drain) noexcept {
        if (!encoder) return true;
        HRESULT hr = S_OK;
        if (drain && active) {
            stage = "drain";
            hr = encoder->ProcessMessage(MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0);
            if (SUCCEEDED(hr)) hr = encoder->ProcessMessage(MFT_MESSAGE_COMMAND_DRAIN, 0);
            if (SUCCEEDED(hr)) {
                // No output is owed in the single-in/single-out mode. A late
                // HaveOutput is a drain contract failure, as is a timeout.
                try { hr = wait_for(METransformDrainComplete, Clock::now() + 500ms, {}); }
                catch (...) { hr = E_FAIL; }
            }
            report(SUCCEEDED(hr) ? Path::drainComplete : Path::drainAborted, hr);
        }
        encoder->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
        encoder->ProcessMessage(MFT_MESSAGE_NOTIFY_END_STREAMING, 0);
        if (manager) encoder->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, 0);
        events.Reset();
        controls.Reset();
        encoder.Reset();
        if (activation) activation->ShutdownObject();
        activation.Reset();
        manager.Reset();
        return SUCCEEDED(hr);
    }
};

MfH264HardwareEncoder::MfH264HardwareEncoder() = default;
MfH264HardwareEncoder::~MfH264HardwareEncoder() { stop(); }

void MfH264HardwareEncoder::reset(const MfH264SourceEncoderConfig& config) {
    stop();
    if (config.preferHardware) {
        impl_ = std::make_unique<Impl>(config);
    } else if (config.onEncoderPath) {
        try { config.onEncoderPath({Path::software, L"H264 Encoder MFT", {}, "software", S_OK}); }
        catch (...) { /* Diagnostics cannot break encoder ownership. */ }
    }
}

MfH264HardwareEncoder::Result MfH264HardwareEncoder::try_encode(
    ID3D11Texture2D* texture, bool forceKeyframe, std::stop_token stop, MfH264EncodedFrame& frame
) {
    if (!impl_) return Result::software;
    // Owner stop retires a pending first event, not an accepted raw frame.
    // The preconfigured software transform drains that frame if needed.
    const HRESULT hr = !impl_->active && stop.stop_requested() ? E_ABORT
        : impl_->process(texture, forceKeyframe, stop, frame);
    if (SUCCEEDED(hr)) return Result::encoded;
    impl_->report(Path::fallback, hr);
    impl_->close(false);
    impl_.reset();
    return Result::software;
}

bool MfH264HardwareEncoder::was_active() const noexcept { return impl_ && impl_->active; }

bool MfH264HardwareEncoder::stop() noexcept {
    const bool drained = !impl_ || impl_->close(true);
    impl_.reset();
    return drained;
}

}  // namespace superconnect
#endif
