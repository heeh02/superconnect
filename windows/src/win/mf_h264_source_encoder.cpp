#include "win/mf_h264_source_encoder.hpp"
#include "win/h264_annex_b.hpp"
#include "win/mf_h264_source_queue.hpp"
#include "win/mf_h264_hardware.hpp"
#include "win/mf_h264_software_types.hpp"
#include "win/source_bgra_to_nv12.hpp"

#ifdef _WIN32

#include <codecapi.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mftransform.h>
#include <wmcodecdsp.h>

#include <algorithm>
#include <future>
#include <limits>
#include <map>
#include <mutex>
#include <optional>
#include <span>
#include <thread>
#include <utility>

namespace superconnect {
namespace {

using Microsoft::WRL::ComPtr;

bool valid_rotation(DXGI_MODE_ROTATION rotation) {
    return rotation == DXGI_MODE_ROTATION_IDENTITY
        || rotation == DXGI_MODE_ROTATION_ROTATE90
        || rotation == DXGI_MODE_ROTATION_ROTATE180
        || rotation == DXGI_MODE_ROTATION_ROTATE270;
}

}  // namespace

struct MfH264SourceEncoder::Impl {
    std::mutex mutex;
    MfH264SourceQueue queue;
    std::thread worker;
    MfH264SourceEncoderConfig config;
    std::uint64_t generation = 0;
    OutputCallback output;
    TerminalCallback terminal;
    bool keyframeRequested = false;
    bool started = false;
    bool failed = false;

    ComPtr<IMFTransform> encoder;
    ComPtr<ICodecAPI> codecApi;
    std::vector<std::uint8_t> sequenceHeader;
    SourceBgraToNv12 converter;
    std::optional<std::int64_t> timestampOrigin;
    std::optional<std::int64_t> lastTimestamp;
    struct Pending { std::uint64_t sourceFrameId; bool requiresIdr; };
    std::map<std::int64_t, Pending> pendingMetadata;
    bool mfStarted = false;
    MfH264HardwareEncoder hardware;
    std::stop_source hardwareStop;

    ~Impl() { stop_and_drain(); }

    bool fail(const char* message) {
        std::scoped_lock lock(mutex);
        if (!failed) {
            failed = true;
            OutputDebugStringA((std::string("[Superconnect Source] ") + message + "\n").c_str());
        }
        return false;
    }

    bool configure_transform() {
        if (FAILED(CoCreateInstance(
                CLSID_CMSH264EncoderMFT, nullptr, CLSCTX_INPROC_SERVER,
                IID_PPV_ARGS(&encoder)))) {
            return fail("Microsoft H.264 encoder MFT is unavailable");
        }
        ComPtr<IMFAttributes> attributes;
        UINT32 asynchronous = 0;
        if (SUCCEEDED(encoder->GetAttributes(&attributes))
            && SUCCEEDED(attributes->GetUINT32(MF_TRANSFORM_ASYNC, &asynchronous))
            && asynchronous != 0) {
            return fail("Microsoft H.264 encoder selected an async MFT; synchronous path required");
        }
        if (FAILED(encoder.As(&codecApi))) {
            return fail("Microsoft H.264 encoder codec controls are unavailable");
        }
        VARIANT lowLatency{};
        VariantInit(&lowLatency);
        lowLatency.vt = VT_BOOL;
        lowLatency.boolVal = VARIANT_TRUE;
        static_cast<void>(codecApi->SetValue(&CODECAPI_AVLowLatencyMode, &lowLatency));
        VariantClear(&lowLatency);

        ComPtr<IMFMediaType> outputType;
        if (FAILED(MFCreateMediaType(&outputType))
            || FAILED(software_h264::set_video_type(outputType.Get(), MFVideoFormat_H264, config))
            || FAILED(outputType->SetUINT32(MF_MT_AVG_BITRATE, config.bitrate))
            || FAILED(encoder->SetOutputType(0, outputType.Get(), 0))) {
            return fail("Microsoft H.264 encoder rejected the output media type");
        }

        ComPtr<IMFMediaType> currentOutputType;
        UINT32 sequenceSize = 0;
        if (FAILED(encoder->GetOutputCurrentType(0, &currentOutputType))
            || FAILED(currentOutputType->GetBlobSize(MF_MT_MPEG_SEQUENCE_HEADER, &sequenceSize))
            || sequenceSize == 0) {
            return fail("Microsoft H.264 encoder did not expose SPS/PPS sequence header");
        }
        std::vector<std::uint8_t> sequence(sequenceSize);
        UINT32 actualSize = sequenceSize;
        if (FAILED(currentOutputType->GetBlob(
                MF_MT_MPEG_SEQUENCE_HEADER, sequence.data(), sequenceSize, &actualSize))) {
            return fail("Microsoft H.264 encoder sequence header could not be read");
        }
        const auto annexHeader = h264::to_annex_b(
            std::span(sequence.data(), actualSize), true);
        if (!annexHeader
            || !h264::contains_nal_type(*annexHeader, 7)
            || !h264::contains_nal_type(*annexHeader, 8)) {
            return fail("Microsoft H.264 sequence header lacks SPS or PPS");
        }
        sequenceHeader = *annexHeader;

        ComPtr<IMFMediaType> inputType;
        if (FAILED(MFCreateMediaType(&inputType))
            || FAILED(software_h264::set_video_type(inputType.Get(), MFVideoFormat_NV12, config))
            || FAILED(inputType->SetUINT32(MF_MT_FIXED_SIZE_SAMPLES, TRUE))
            || FAILED(inputType->SetUINT32(MF_MT_ALL_SAMPLES_INDEPENDENT, TRUE))
            || FAILED(encoder->SetInputType(0, inputType.Get(), 0))) {
            return fail("Microsoft H.264 encoder rejected the NV12 input media type");
        }
        encoder->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
        encoder->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);
        return true;
    }

    bool make_sample(
        ID3D11Texture2D* texture,
        std::int64_t timestamp,
        bool keyframe,
        ComPtr<IMFSample>& sample
    ) {
        ComPtr<IMFMediaBuffer> buffer;
        const auto size = static_cast<DWORD>(converter.byte_count());
        if (!size || FAILED(MFCreateMemoryBuffer(size, &buffer))
            || FAILED(MFCreateSample(&sample))) return false;
        BYTE* data = nullptr;
        DWORD capacity = 0;
        if (FAILED(buffer->Lock(&data, &capacity, nullptr))) return false;
        const bool converted = data && capacity >= size
            && converter.convert(texture, std::span<std::uint8_t>(data, size));
        if (FAILED(buffer->Unlock()) || !converted) return fail("NV12 input conversion failed");
        const LONGLONG duration = static_cast<LONGLONG>(
            10'000'000LL * config.frameRateDenominator / config.frameRateNumerator);
        return SUCCEEDED(buffer->SetCurrentLength(size))
            && SUCCEEDED(sample->AddBuffer(buffer.Get()))
            && SUCCEEDED(sample->SetSampleTime(timestamp))
            && SUCCEEDED(sample->SetSampleDuration(duration))
            && SUCCEEDED(sample->SetUINT32(MFSampleExtension_CleanPoint, keyframe ? TRUE : FALSE));
    }

    bool emit(IMFSample* sample) {
        LONGLONG timestamp = 0;
        if (sample == nullptr || FAILED(sample->GetSampleTime(&timestamp))) {
            return fail("H.264 output sample has no timestamp");
        }
        const auto found = pendingMetadata.find(timestamp);
        if (found == pendingMetadata.end()) return fail("H.264 output timestamp is not pending");
        ComPtr<IMFMediaBuffer> buffer;
        if (FAILED(sample->ConvertToContiguousBuffer(&buffer))) return false;
        BYTE* data = nullptr;
        DWORD length = 0;
        if (FAILED(buffer->Lock(&data, nullptr, &length))) return false;
        std::vector<std::uint8_t> payload(data, data + length);
        buffer->Unlock();
        const auto annexB = h264::to_annex_b(payload, false);
        if (!annexB) return fail("H.264 output is not Annex-B or four-byte NALU length format");
        // A sample attribute cannot establish a new decoder reference chain.
        // In particular, never forward a predicted frame on an adapter switch.
        const bool keyframe = h264::contains_nal_type(*annexB, 5);
        if (!keyframe && (found->second.requiresIdr || !h264::contains_nal_type(*annexB, 1)))
            return fail("Microsoft H.264 encoder did not produce the required picture type");
        std::vector<std::uint8_t> bytes;
        if (keyframe && !h264::has_parameter_sets_before_idr(*annexB)) {
            bytes.insert(bytes.end(), sequenceHeader.begin(), sequenceHeader.end());
        }
        bytes.insert(bytes.end(), annexB->begin(), annexB->end());
        if (keyframe && !h264::has_parameter_sets_before_idr(bytes))
            return fail("Microsoft H.264 IDR is missing parameter sets");
        MfH264EncodedFrame frame{
            generation, found->second.sourceFrameId, timestamp, keyframe, std::move(bytes)
        };
        pendingMetadata.erase(found);
        try {
            output(std::move(frame));
        } catch (...) {
            return fail("H.264 output callback threw");
        }
        return true;
    }

    bool drain_output() {
        while (encoder) {
            MFT_OUTPUT_STREAM_INFO info{};
            if (FAILED(encoder->GetOutputStreamInfo(0, &info))) return false;
            ComPtr<IMFSample> owned;
            if ((info.dwFlags & MFT_OUTPUT_STREAM_PROVIDES_SAMPLES) == 0) {
                ComPtr<IMFMediaBuffer> buffer;
                const auto bytes = software_h264::output_buffer_size(info.cbSize, config);
                if (!bytes) return fail("H.264 output buffer size is out of range");
                if (FAILED(MFCreateMemoryBuffer(*bytes, &buffer))
                    || FAILED(MFCreateSample(&owned))
                    || FAILED(owned->AddBuffer(buffer.Get()))) return false;
            }
            MFT_OUTPUT_DATA_BUFFER data{};
            data.dwStreamID = 0;
            data.pSample = owned.Get();
            DWORD status = 0;
            const HRESULT result = encoder->ProcessOutput(0, 1, &data, &status);
            if (data.pEvents) data.pEvents->Release();
            if (result == MF_E_TRANSFORM_NEED_MORE_INPUT) return true;
            if (result == MF_E_TRANSFORM_STREAM_CHANGE
                || FAILED(result) || data.pSample == nullptr) return false;
            ComPtr<IMFSample> produced;
            if (data.pSample == owned.Get()) produced = owned;
            else produced.Attach(data.pSample);
            if (!emit(produced.Get())) return false;
        }
        return false;
    }

    bool process_frame(MfH264SourceQueue::Frame frame, bool forceKeyframe) {
        if (frame.rotation != config.rotation) return fail("capture rotation changed for encoder generation");
        if (!timestampOrigin) timestampOrigin = frame.compositorTime;
        if (frame.compositorTime < *timestampOrigin) return fail("capture timestamp moved backwards");
        const auto timestamp = frame.compositorTime - *timestampOrigin;
        if (lastTimestamp && timestamp < *lastTimestamp) return fail("capture timestamps are not monotonic");
        lastTimestamp = timestamp;
        if (config.preferHardware) {
            MfH264EncodedFrame encoded{generation, frame.sourceFrameId, timestamp, false, {}};
            const bool wasActive = hardware.was_active();
            const auto result = hardware.try_encode(
                frame.texture.Get(), forceKeyframe, hardwareStop.get_token(), encoded);
            if (result == MfH264HardwareEncoder::Result::encoded) {
                output(std::move(encoded));
                return true;
            }
            // Replay this exact raw frame once through the already configured
            // software transform. Never continue the hardware prediction chain.
            forceKeyframe = forceKeyframe || wasActive;
        }
        if (forceKeyframe) {
            VARIANT force{};
            VariantInit(&force);
            force.vt = VT_UI4;
            force.ulVal = 1;
            const HRESULT result = codecApi->SetValue(&CODECAPI_AVEncVideoForceKeyFrame, &force);
            VariantClear(&force);
            if (FAILED(result)) return fail("Microsoft H.264 encoder rejected keyframe request");
        }
        ComPtr<IMFSample> sample;
        if (!make_sample(frame.texture.Get(), timestamp, forceKeyframe, sample)) return false;
        HRESULT result = encoder->ProcessInput(0, sample.Get(), 0);
        if (result == MF_E_NOTACCEPTING) {
            if (!drain_output()) return false;
            result = encoder->ProcessInput(0, sample.Get(), 0);
        }
        if (FAILED(result)) return fail("Microsoft H.264 encoder rejected an NV12 sample");
        if (!pendingMetadata.emplace(timestamp, Pending{frame.sourceFrameId, forceKeyframe}).second) {
            return fail("duplicate H.264 sample timestamp");
        }
        return drain_output();
    }

    void release_media_foundation() {
        if (!hardware.stop()) fail("Hardware H.264 encoder drain failed");
        if (encoder) {
            // Never deliver a delayed access unit after announcing a broken generation.
            if (!failed) {
                if (FAILED(encoder->ProcessMessage(MFT_MESSAGE_COMMAND_DRAIN, 0))
                    || !drain_output() || !pendingMetadata.empty())
                    fail("Microsoft H.264 encoder drain failed");
            }
            encoder->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
            encoder->ProcessMessage(MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0);
        }
        pendingMetadata.clear();
        converter.reset();
        codecApi.Reset();
        encoder.Reset();
        sequenceHeader.clear();
        timestampOrigin.reset();
        lastTimestamp.reset();
        if (mfStarted) {
            MFShutdown();
            mfStarted = false;
        }
    }

    bool encode_frames() {
        for (;;) {
            MfH264SourceQueue::Frame frame;
            bool forceKeyframe = false;
            {
                std::unique_lock lock(mutex);
                const auto result = queue.take(lock, !pendingMetadata.empty(), frame);
                if (result == MfH264SourceQueue::Result::stopped) return true;
                if (result == MfH264SourceQueue::Result::timeout) {
                    lock.unlock();
                    return fail("H.264 encoder timed out waiting for pending output");
                }
                forceKeyframe = std::exchange(keyframeRequested, false);
            }
            if (!process_frame(std::move(frame), forceKeyframe)) return false;
        }
    }

    void report_terminal() {
        TerminalCallback notify;
        {
            std::scoped_lock lock(mutex);
            failed = true;
            if (!queue.stopping()) notify = std::move(terminal);
            queue.reset();
        }
        if (!notify) return;
        try {
            notify(generation);
        } catch (...) {
            OutputDebugStringA("[Superconnect Source] H.264 terminal callback threw\n");
        }
    }

    void worker_loop(std::promise<bool> readyPromise) {
        const HRESULT com = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
        if (FAILED(com)) {
            fail("encoder worker COM initialization failed");
            readyPromise.set_value(false);
            return;
        }
        if (!converter.configure(config.width, config.height)) {
            fail("BGRA-to-NV12 converter configuration failed");
            readyPromise.set_value(false);
            CoUninitialize();
            return;
        }
        if (FAILED(MFStartup(MF_VERSION, config.preferHardware ? MFSTARTUP_FULL : MFSTARTUP_LITE))) {
            fail("Media Foundation startup failed");
            readyPromise.set_value(false);
            CoUninitialize();
            return;
        }
        mfStarted = true;
        if (!configure_transform()) {
            readyPromise.set_value(false);
            release_media_foundation();
            CoUninitialize();
            return;
        }
        {
            std::scoped_lock lock(mutex);
            started = true;
        }
        readyPromise.set_value(true);
        try {
            hardware.reset(config);
            if (!encode_frames()) report_terminal();
        } catch (...) {
            report_terminal();
        }
        release_media_foundation();
        {
            std::scoped_lock lock(mutex);
            started = false;
        }
        if (com == S_OK || com == S_FALSE) CoUninitialize();
    }

    bool start_encoder(
        const MfH264SourceEncoderConfig& requestedConfig,
        std::uint64_t requestedGeneration,
        OutputCallback callback,
        TerminalCallback onTerminal
    ) {
        stop_and_drain();
        if (!callback || requestedGeneration == 0 || requestedConfig.width <= 0
            || requestedConfig.height <= 0 || requestedConfig.width % 2 != 0
            || requestedConfig.height % 2 != 0 || requestedConfig.frameRateNumerator <= 0
            || requestedConfig.frameRateDenominator <= 0 || requestedConfig.bitrate == 0
            || !valid_rotation(requestedConfig.rotation)) return false;
        {
            std::scoped_lock lock(mutex);
            config = requestedConfig;
            hardwareStop = std::stop_source{};
            generation = requestedGeneration;
            output = std::move(callback);
            terminal = std::move(onTerminal);
            keyframeRequested = true;
            started = false;
            failed = false;
            queue.reset();
            pendingMetadata.clear();
            timestampOrigin.reset();
            lastTimestamp.reset();
        }
        std::promise<bool> promise;
        auto future = promise.get_future();
        worker = std::thread([
            this, promise = std::move(promise)
        ]() mutable { worker_loop(std::move(promise)); });
        const bool configured = future.get();
        if (!configured && worker.joinable()) worker.join();
        return configured;
    }

    bool submit(
        ID3D11Texture2D* texture,
        std::uint64_t sourceFrameId,
        std::int64_t compositorTime,
        DXGI_MODE_ROTATION rotation
    ) {
        if (texture == nullptr || sourceFrameId == 0 || compositorTime < 0) return false;
        std::scoped_lock lock(mutex);
        if (!started || failed || rotation != config.rotation) return false;
        return queue.push({ComPtr<ID3D11Texture2D>(texture), sourceFrameId, compositorTime, rotation});
    }

    bool request() {
        std::scoped_lock lock(mutex);
        if (!started || failed || queue.stopping()) return false;
        keyframeRequested = true;
        return true;
    }

    bool stop_and_drain() noexcept {
        std::thread workerToJoin;
        {
            std::scoped_lock lock(mutex);
            if (!worker.joinable()) return !failed;
            queue.stop();
            hardwareStop.request_stop();
            workerToJoin = std::move(worker);
        }
        if (workerToJoin.joinable()) workerToJoin.join();
        std::scoped_lock lock(mutex);
        return !failed;
    }
};

MfH264SourceEncoder::MfH264SourceEncoder() : impl_(std::make_unique<Impl>()) {}

MfH264SourceEncoder::~MfH264SourceEncoder() = default;

bool MfH264SourceEncoder::start(
    const MfH264SourceEncoderConfig& config,
    std::uint64_t generation,
    OutputCallback callback,
    TerminalCallback terminal
) {
    return impl_->start_encoder(config, generation, std::move(callback), std::move(terminal));
}

bool MfH264SourceEncoder::submit_frame(
    ID3D11Texture2D* texture,
    std::uint64_t sourceFrameId,
    std::int64_t systemRelativeTime100ns,
    DXGI_MODE_ROTATION rotation
) {
    return impl_->submit(texture, sourceFrameId, systemRelativeTime100ns, rotation);
}

bool MfH264SourceEncoder::request_keyframe() {
    return impl_->request();
}

bool MfH264SourceEncoder::stop_and_drain() noexcept {
    return impl_->stop_and_drain();
}

}  // namespace superconnect

#endif
