#include "win/h264_annex_b.hpp"
#include "win/source_bgra_to_nv12.hpp"
#include "win/mf_h264_source_encoder.hpp"
#include "win/mf_h264_source_queue.hpp"
#include "win/mf_video_decoder.hpp"
#include "win/windows_source_capture.hpp"
#include "win/windows_source_frame_copy.hpp"

#ifdef _WIN32

#include "decoder_sample_replay.hpp"
#include "decoder_surface_replay.hpp"

#include <d3d11.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mftransform.h>
#include <objbase.h>
#include <wmcodecdsp.h>
#include <wrl/client.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <future>
#include <iostream>
#include <iterator>
#include <mutex>
#include <string_view>
#include <vector>

namespace {

using Microsoft::WRL::ComPtr;
using superconnect::MfH264EncodedFrame;

void require(bool condition, std::string_view message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        std::exit(1);
    }
}

ComPtr<ID3D11Device> make_device(bool& hardware) {
    const D3D_FEATURE_LEVEL levels[]{
        D3D_FEATURE_LEVEL_11_1,
        D3D_FEATURE_LEVEL_11_0,
    };
    D3D_FEATURE_LEVEL selected{};
    ComPtr<ID3D11Device> device;
    ComPtr<ID3D11DeviceContext> context;
    HRESULT result = D3D11CreateDevice(
        nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
        levels, static_cast<UINT>(std::size(levels)), D3D11_SDK_VERSION,
        &device, &selected, &context
    );
    hardware = SUCCEEDED(result);
    if (FAILED(result)) {
        result = D3D11CreateDevice(
            nullptr, D3D_DRIVER_TYPE_WARP, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
            levels, static_cast<UINT>(std::size(levels)), D3D11_SDK_VERSION,
            &device, &selected, &context
        );
    }
    require(SUCCEEDED(result) && device, "Windows D3D11 device is available");
    return device;
}

ComPtr<ID3D11Texture2D> make_test_texture(
    ID3D11Device* device,
    std::uint32_t width,
    std::uint32_t height
) {
    D3D11_TEXTURE2D_DESC description{};
    description.Width = width;
    description.Height = height;
    description.MipLevels = 1;
    description.ArraySize = 1;
    description.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    description.SampleDesc.Count = 1;
    description.Usage = D3D11_USAGE_DEFAULT;
    ComPtr<ID3D11Texture2D> texture;
    require(
        SUCCEEDED(device->CreateTexture2D(&description, nullptr, &texture)),
        "synthetic BGRA texture is created"
    );
    ComPtr<ID3D11DeviceContext> context;
    device->GetImmediateContext(&context);
    std::vector<std::uint8_t> pixels(width * height * 4);
    for (std::uint32_t y = 0; y < height; ++y) {
        for (std::uint32_t x = 0; x < width; ++x) {
            const std::size_t offset = (static_cast<std::size_t>(y) * width + x) * 4;
            pixels[offset + 0] = static_cast<std::uint8_t>((x * 3 + y) & 0xFFU);
            pixels[offset + 1] = static_cast<std::uint8_t>((y * 5 + x) & 0xFFU);
            pixels[offset + 2] = static_cast<std::uint8_t>((x + y * 7) & 0xFFU);
            pixels[offset + 3] = 0xFFU;
        }
    }
    context->UpdateSubresource(texture.Get(), 0, nullptr, pixels.data(), width * 4, 0);
    context->Flush();
    return texture;
}

bool starts_with_annex_b(const std::vector<std::uint8_t>& bytes) {
    return bytes.size() >= 4 && bytes[0] == 0 && bytes[1] == 0
        && (bytes[2] == 1 || (bytes[2] == 0 && bytes[3] == 1));
}

std::array<std::uint8_t, 4> read_pixel(
    ID3D11Device* device,
    ID3D11Texture2D* texture,
    std::uint32_t x,
    std::uint32_t y
) {
    D3D11_TEXTURE2D_DESC description{};
    texture->GetDesc(&description);
    description.Usage = D3D11_USAGE_STAGING;
    description.BindFlags = 0;
    description.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    description.MiscFlags = 0;
    ComPtr<ID3D11Texture2D> staging;
    require(SUCCEEDED(device->CreateTexture2D(&description, nullptr, &staging)), "pixel readback texture creates");
    ComPtr<ID3D11DeviceContext> context;
    device->GetImmediateContext(&context);
    context->CopyResource(staging.Get(), texture);
    context->Flush();
    D3D11_MAPPED_SUBRESOURCE mapped{};
    require(SUCCEEDED(context->Map(staging.Get(), 0, D3D11_MAP_READ, 0, &mapped)), "pixel readback maps");
    const auto* pixel = static_cast<const std::uint8_t*>(mapped.pData)
        + static_cast<std::size_t>(y) * mapped.RowPitch + x * 4;
    const std::array<std::uint8_t, 4> result{pixel[0], pixel[1], pixel[2], pixel[3]};
    context->Unmap(staging.Get(), 0);
    return result;
}

void overwrite_texture(
    ID3D11Device* device,
    ID3D11Texture2D* texture,
    std::uint32_t width,
    std::uint32_t height
) {
    ComPtr<ID3D11DeviceContext> context;
    device->GetImmediateContext(&context);
    std::vector<std::uint8_t> pixels(width * height * 4, 0);
    for (std::size_t offset = 0; offset < pixels.size(); offset += 4) {
        pixels[offset + 0] = 0xE1;
        pixels[offset + 1] = 0xD2;
        pixels[offset + 2] = 0xC3;
        pixels[offset + 3] = 0xFF;
    }
    context->UpdateSubresource(texture, 0, nullptr, pixels.data(), width * 4, 0);
    context->Flush();
}

void test_pending_output_wait() {
    using Queue = superconnect::MfH264SourceQueue;
    Queue queue;
    std::mutex mutex;
    std::unique_lock lock(mutex);
    Queue::Frame frame;
    const auto immediate = std::chrono::milliseconds::zero();
    require(queue.take(lock, true, frame, immediate) == Queue::Result::timeout,
            "an outstanding sample cannot block a serial producer forever");
    require(queue.push({{}, 11, 100}), "delayed encoder accepts an additional input");
    require(queue.take(lock, true, frame, immediate) == Queue::Result::frame
                && frame.sourceFrameId == 11,
            "available input continues a delayed transform before timing out");
    require(queue.push({{}, 12, 200}), "a final input can be queued before drain");
    queue.stop();
    require(queue.take(lock, true, frame, immediate) == Queue::Result::frame
                && frame.sourceFrameId == 12,
            "drain preserves already accepted input");
    require(queue.take(lock, true, frame, immediate) == Queue::Result::stopped,
            "owner drain takes priority over an outstanding output timeout");
    require(queue.take(lock, false, frame, immediate) == Queue::Result::stopped,
            "idle worker stops without a timeout");
}

void test_worker_failure(
    ID3D11Device* device,
    ID3D11Texture2D* validTexture,
    const superconnect::MfH264SourceEncoderConfig& config
) {
    const auto resized = make_test_texture(device, config.width + 2, config.height);
    std::promise<std::uint64_t> terminal;
    auto notified = terminal.get_future();
    unsigned terminalCount = 0;
    std::vector<MfH264EncodedFrame> output;
    superconnect::MfH264SourceEncoder encoder;
    const auto emit = [&](MfH264EncodedFrame frame) { output.push_back(std::move(frame)); };
    const auto failed = [&](std::uint64_t generation) {
        require(!encoder.request_keyframe(), "terminal callback runs unlocked after closing input");
        if (++terminalCount == 1) terminal.set_value(generation);
    };
    require(encoder.start(config, 78, emit, failed), "worker failure fixture starts");
    require(encoder.submit_frame(resized.Get(), 1, 10'000'000, config.rotation),
            "a changed texture is queued for worker-side conversion");
    require(notified.wait_for(std::chrono::seconds(2)) == std::future_status::ready
                && notified.get() == 78,
            "conversion failure reports the active generation without another input or stop");
    require(!encoder.submit_frame(validTexture, 2, 10'333'333, config.rotation),
            "terminal generation refuses later submissions");
    require(!encoder.stop_and_drain(), "worker conversion failure is retained through drain");
    require(terminalCount == 1 && output.empty(),
            "one terminal signal ends the generation without a synthetic output");

    require(encoder.start(config, 79, emit, failed), "a fresh generation starts after failure");
    require(encoder.submit_frame(validTexture, 1, 20'000'000, config.rotation),
            "restarted encoder accepts a valid texture");
    require(encoder.stop_and_drain(), "owner stop drains the restarted encoder");
    require(terminalCount == 1 && output.size() == 1 && output.front().generation == 79
                && output.front().keyframe,
            "normal drain returns a fresh IDR without a late or duplicate terminal signal");
}

bool decode_with_bounded_microsoft_drain(const std::vector<std::uint8_t>& bytes, int width, int height) {
    if (FAILED(MFStartup(MF_VERSION, MFSTARTUP_FULL))) return false;
    bool decoded = false;
    ComPtr<IMFTransform> decoder;
    do {
        if (FAILED(CoCreateInstance(
                CLSID_CMSH264DecoderMFT, nullptr, CLSCTX_INPROC_SERVER,
                IID_PPV_ARGS(&decoder)))) break;
        ComPtr<IMFMediaType> input;
        if (FAILED(MFCreateMediaType(&input))
            || FAILED(input->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video))
            || FAILED(input->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_H264))
            || FAILED(MFSetAttributeSize(input.Get(), MF_MT_FRAME_SIZE, width, height))
            || FAILED(MFSetAttributeRatio(input.Get(), MF_MT_FRAME_RATE, 30, 1))
            || FAILED(MFSetAttributeRatio(input.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1))
            || FAILED(input->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive))
            || FAILED(decoder->SetInputType(0, input.Get(), 0))) break;

        ComPtr<IMFMediaType> output;
        bool outputConfigured = false;
        for (DWORD index = 0;; ++index) {
            output.Reset();
            const HRESULT result = decoder->GetOutputAvailableType(0, index, &output);
            if (result == MF_E_NO_MORE_TYPES) break;
            GUID subtype{};
            if (SUCCEEDED(result) && SUCCEEDED(output->GetGUID(MF_MT_SUBTYPE, &subtype))
                && subtype == MFVideoFormat_NV12) {
                outputConfigured = SUCCEEDED(decoder->SetOutputType(0, output.Get(), 0));
                break;
            }
        }
        if (!outputConfigured) break;
        decoder->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
        decoder->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);

        ComPtr<IMFMediaBuffer> buffer;
        ComPtr<IMFSample> sample;
        if (FAILED(MFCreateMemoryBuffer(static_cast<DWORD>(bytes.size()), &buffer))
            || FAILED(MFCreateSample(&sample))) break;
        BYTE* destination = nullptr;
        DWORD capacity = 0;
        if (FAILED(buffer->Lock(&destination, &capacity, nullptr)) || capacity < bytes.size()) {
            break;
        }
        std::memcpy(destination, bytes.data(), bytes.size());
        buffer->Unlock();
        if (FAILED(buffer->SetCurrentLength(static_cast<DWORD>(bytes.size())))
            || FAILED(sample->AddBuffer(buffer.Get()))
            || FAILED(sample->SetSampleTime(0))
            || FAILED(sample->SetSampleDuration(333333))
            || FAILED(sample->SetUINT32(MFSampleExtension_CleanPoint, TRUE))
            || FAILED(decoder->ProcessInput(0, sample.Get(), 0))) break;

        MFT_OUTPUT_STREAM_INFO info{};
        if (FAILED(decoder->GetOutputStreamInfo(0, &info))) break;
        auto read_output = [&]() {
            ComPtr<IMFSample> owned;
            if ((info.dwFlags & MFT_OUTPUT_STREAM_PROVIDES_SAMPLES) == 0) {
                ComPtr<IMFMediaBuffer> outputBuffer;
                if (FAILED(MFCreateMemoryBuffer(std::max<DWORD>(info.cbSize, 64 * 1024), &outputBuffer))
                    || FAILED(MFCreateSample(&owned))
                    || FAILED(owned->AddBuffer(outputBuffer.Get()))) return false;
            }
            MFT_OUTPUT_DATA_BUFFER outputBuffer{};
            outputBuffer.dwStreamID = 0;
            outputBuffer.pSample = owned.Get();
            DWORD status = 0;
            const HRESULT result = decoder->ProcessOutput(0, 1, &outputBuffer, &status);
            if (outputBuffer.pEvents) outputBuffer.pEvents->Release();
            if (result == MF_E_TRANSFORM_NEED_MORE_INPUT) return true;
            if (result == MF_E_TRANSFORM_STREAM_CHANGE) {
                for (DWORD index = 0; index < 64; ++index) {
                    ComPtr<IMFMediaType> recommended;
                    if (FAILED(decoder->GetOutputAvailableType(0, index, &recommended))) return false;
                    GUID subtype{};
                    if (SUCCEEDED(recommended->GetGUID(MF_MT_SUBTYPE, &subtype))
                        && subtype == MFVideoFormat_NV12) {
                        return SUCCEEDED(decoder->SetOutputType(0, recommended.Get(), 0))
                            && SUCCEEDED(decoder->GetOutputStreamInfo(0, &info));
                    }
                }
                return false;
            }
            if (FAILED(result) || outputBuffer.pSample == nullptr) return false;
            ComPtr<IMFMediaBuffer> produced;
            if (SUCCEEDED(outputBuffer.pSample->ConvertToContiguousBuffer(&produced))) {
                DWORD length = 0;
                decoded = SUCCEEDED(produced->GetCurrentLength(&length)) && length != 0;
            }
            if (outputBuffer.pSample != owned.Get()) outputBuffer.pSample->Release();
            return true;
        };
        static_cast<void>(read_output());
        decoder->ProcessMessage(MFT_MESSAGE_COMMAND_DRAIN, 0);
        for (int attempt = 0; attempt < 4 && !decoded; ++attempt) {
            if (!read_output()) break;
        }
        decoder->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
    } while (false);
    decoder.Reset();
    MFShutdown();
    return decoded;
}

void test_conversion(ID3D11Device* device) {
    using Byte = std::uint8_t;
    superconnect::SourceBgraToNv12 convert;
    require(!convert.configure(7, 6) && !convert.configure(8, 3), "reject odd geometry");
    require(!convert.configure(131072, 65536), "reject unrepresentable MF sample length");
    ComPtr<ID3D11DeviceContext> context;
    device->GetImmediateContext(&context);
    for (const int width : {2, 6, 8, 10, 14, 16, 18, 62, 130, 1920, 3840}) {
        constexpr int height = 28;
        const auto image = make_test_texture(device, width, height);
        std::vector<Byte> bgra(width * height * 4);
        std::uint32_t seed = 824;
        for (auto& byte : bgra) {
            seed = seed * 1664525U + 1013904223U;
            byte = static_cast<Byte>(seed >> 24);
        }
        // Saturated, black, white, alpha-varying and mixed 2x2 blocks.
        for (int y = 0; y < 8; ++y) {
            for (int x = 0; x < width; ++x) {
                for (int c = 0; c < 3; ++c) {
                    bgra[(y * width + x) * 4 + c] = (((y / 2 + x / 2) >> c) & 1) ? 255 : 0;
                }
            }
        }
        context->UpdateSubresource(image.Get(), 0, nullptr, bgra.data(), width * 4, 0);
        require(convert.configure(width, height), "valid NV12 geometry");
        const auto size = convert.byte_count();
        require(size == width * height * 3u / 2u, "exact MF input size");
        std::vector<Byte> bytes(size + 2, 0x9a);
        auto output = std::span<Byte>(bytes).subspan(1, size);
        require(!convert.convert(image.Get(), output.first(size - 1)), "reject undersized output");
        require(convert.convert(image.Get(), output), "convert to unaligned destination");
        require(bytes.front() == 0x9a && bytes.back() == 0x9a, "keep guards intact");
        for (int y = 0; y < height; y += 2) {
            for (int x = 0; x < width; x += 2) {
                int b = 0, g = 0, r = 0;
                for (int row = 0; row < 2; ++row) {
                    for (int col = 0; col < 2; ++col) {
                        const auto at = (y + row) * width + x + col;
                        const auto* p = bgra.data() + 4 * at;
                        b += p[0]; g += p[1]; r += p[2];
                        const auto luma = ((47 * p[2] + 157 * p[1] + 16 * p[0] + 128) >> 8) + 16;
                        require(output[at] == luma, "exact luma including row padding and tails");
                    }
                }
                b /= 4; g /= 4; r /= 4;
                const auto at = width * height + y / 2 * width + x;
                require(output[at] == ((-26 * r - 87 * g + 112 * b + 128) >> 8) + 128,
                        "exact U average and rounding");
                require(output[at+1] == ((112 * r - 102 * g - 10 * b + 128) >> 8) + 128,
                        "exact V average and rounding");
            }
        }
        convert.reset();
        require(convert.byte_count() == 0 && !convert.convert(image.Get(), output), "reset drops staging");
    }
}

}  // namespace

int main(int argc, char** argv) {
    const HRESULT com = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    require(SUCCEEDED(com), "test COM apartment initializes");
    bool hardware = false;
    auto device = make_device(hardware);
    if (argc != 1) {
        const bool compareNull = argc == 4 && std::string_view(argv[3]) == "--compare-null-device";
        const bool renderWindow = argc == 4 && std::string_view(argv[3]) == "--render-window";
        const bool pipelineWindow = argc == 4 && std::string_view(argv[3]) == "--pipeline-window";
        const bool bootstrapBurst = argc == 4
            && std::string_view(argv[3]) == "--pipeline-bootstrap-burst";
        if ((argc != 3 && !compareNull && !renderWindow && !pipelineWindow && !bootstrapBurst)
            || std::string_view(argv[1]) != "--decoder-samples") {
            std::cerr << "Usage: --decoder-samples DIRECTORY "
                         "[--compare-null-device|--render-window|--pipeline-window|"
                         "--pipeline-bootstrap-burst]\n";
            if (com == S_OK || com == S_FALSE) CoUninitialize();
            return 2;
        }
        std::cout << "REPLAY_DEVICE=" << (hardware ? "hardware" : "WARP") << '\n';
        const int result = bootstrapBurst
            ? decoder_surface_replay::run_pipeline_bootstrap_burst(argv[2])
            : pipelineWindow
                ? decoder_surface_replay::run_pipeline(argv[2])
                : renderWindow
                    ? decoder_surface_replay::run(argv[2])
                    : decoder_sample_replay::run(argv[2], device.Get(), compareNull);
        if (com == S_OK || com == S_FALSE) CoUninitialize();
        return result;
    }
    test_conversion(device.Get());
    constexpr int width = 64;
    // Even visible height with coded macroblock padding exercises decoder stream change.
    constexpr int height = 50;
    const auto texture = make_test_texture(device.Get(), width, height);
    ComPtr<ID3D11DeviceContext> deviceContext;
    device->GetImmediateContext(&deviceContext);
    superconnect::WindowsSourceFrameCopy frameCopy;
    ComPtr<ID3D11Texture2D> ownedTexture;
    require(
        frameCopy.copy(
            device.Get(), deviceContext.Get(), texture.Get(), width, height, ownedTexture),
        "WGC frame texture is copied into an adapter-owned texture"
    );
    const std::array<std::uint8_t, 4> originalPixel{11, 13, 17, 0xFF};
    require(
        read_pixel(device.Get(), ownedTexture.Get(), 3, 2) == originalPixel,
        "owned frame copy preserves the source pixels"
    );
    overwrite_texture(device.Get(), texture.Get(), width, height);
    require(
        read_pixel(device.Get(), ownedTexture.Get(), 3, 2) == originalPixel,
        "owned frame copy survives source texture reuse"
    );
    require(
        read_pixel(device.Get(), texture.Get(), 3, 2) != originalPixel,
        "source texture was mutated after the copy"
    );

    superconnect::MfH264SourceEncoder encoder;
    const superconnect::MfH264SourceEncoderConfig config{
        .width = width,
        .height = height,
        .rotation = DXGI_MODE_ROTATION_IDENTITY,
        .frameRateNumerator = 30,
        .frameRateDenominator = 1,
        .bitrate = 2'000'000,
    };
    test_pending_output_wait();
    test_worker_failure(device.Get(), ownedTexture.Get(), config);
    std::vector<MfH264EncodedFrame> encoded;
    require(
        encoder.start(config, 77, [&](MfH264EncodedFrame frame) {
            encoded.push_back(std::move(frame));
        }),
        "synchronous Microsoft H.264 encoder configures"
    );
    require(
        !encoder.submit_frame(
            texture.Get(), 1, 10'000'000, DXGI_MODE_ROTATION_ROTATE90),
        "rotation mismatch is rejected without swapping dimensions"
    );
    require(
        encoder.submit_frame(
            ownedTexture.Get(), 1, 10'000'000, DXGI_MODE_ROTATION_IDENTITY),
        "owned frame copy is accepted by the bounded encoder queue"
    );
    require(encoder.stop_and_drain(), "encoder worker drains and stops");
    require(encoded.size() == 1, "one synthetic frame produces one encoded frame");
    const auto& frame = encoded.front();
    require(frame.generation == 77 && frame.sourceFrameId == 1, "output identity is preserved");
    require(frame.timestamp100ns == 0, "first compositor timestamp is normalized to zero");
    require(frame.keyframe, "first submitted frame is explicitly forced to IDR");
    require(starts_with_annex_b(frame.annexB), "encoded output is Annex-B");
    require(
        superconnect::h264::contains_nal_type(frame.annexB, 7)
            && superconnect::h264::contains_nal_type(frame.annexB, 8)
            && superconnect::h264::contains_nal_type(frame.annexB, 5),
        "every IDR output carries SPS, PPS and IDR NAL units"
    );

    // Exercise the existing product decoder wrapper's live acceptance path. Its public API does
    // not expose a bounded end-of-stream drain; the same official MFT is drained below so actual
    // decoded output remains an executable assertion rather than an unobserved live buffer.
    std::size_t liveDecoderOutputs = 0;
    superconnect::MfVideoDecoder decoder(
        [&](ID3D11Texture2D*, UINT, const superconnect::DecoderFrameFact&) {
            ++liveDecoderOutputs;
            return true;
        },
        [&](std::vector<std::uint8_t> pixels, const superconnect::DecoderFrameFact&) {
            require(pixels.size() == width * height * 3 / 2,
                    "cropped NV12 contains only visible Y and UV rows");
            ++liveDecoderOutputs;
            return true;
        },
        {}, {}, {}
    );
    superconnect::VideoConfig videoConfig;
    videoConfig.width = width;
    videoConfig.height = height;
    videoConfig.refreshRate = 30;
    videoConfig.codec = "h264";
    videoConfig.hdr = "off";
    require(decoder.configure(videoConfig, nullptr), "existing MF decoder configures");
    superconnect::DecoderFrameFact fact;
    fact.sessionGeneration = frame.generation;
    fact.generation = frame.generation;
    fact.sourceFrameId = frame.sourceFrameId;
    fact.anchor = true;
    fact.streamEpoch = 1;
    fact.recoveryId = 1;
    require(
        decoder.submit(frame.annexB, frame.keyframe, fact),
        "existing MF decoder accepts the encoded Annex-B frame"
    );
    require(liveDecoderOutputs == 1,
            "low-latency MF decoder delivers the first frame to a real output consumer");
    decoder.reset();
    require(
        decode_with_bounded_microsoft_drain(frame.annexB, width, height),
        "official Microsoft decoder drains a decoded frame"
    );

    superconnect::MfH264SourceEncoder serialEncoder;
    std::mutex serialMutex;
    std::condition_variable serialReady;
    std::vector<MfH264EncodedFrame> serialEncoded;
    require(
        serialEncoder.start(config, 87, [&](MfH264EncodedFrame serialFrame) {
            std::scoped_lock lock(serialMutex);
            serialEncoded.push_back(std::move(serialFrame));
            serialReady.notify_all();
        }),
        "paced encoder configures"
    );
    auto wait_for_serial_output = [&](std::size_t expected) {
        std::unique_lock lock(serialMutex);
        require(
            serialReady.wait_for(lock, std::chrono::seconds(2), [&] {
                return serialEncoded.size() >= expected;
            }),
            "paced submit is followed by its encoded output"
        );
    };
    for (std::uint64_t sourceFrameId = 101; sourceFrameId <= 103; ++sourceFrameId) {
        const auto timestamp = 30'000'000
            + static_cast<std::int64_t>(sourceFrameId - 101) * 333'333;
        require(
            serialEncoder.submit_frame(
                ownedTexture.Get(), sourceFrameId, timestamp,
                DXGI_MODE_ROTATION_IDENTITY),
            "paced encoder accepts the next frame after the prior submit"
        );
        wait_for_serial_output(static_cast<std::size_t>(sourceFrameId - 100));
    }
    require(serialEncoder.stop_and_drain(), "paced encoder drains and stops");
    require(serialEncoded.size() == 3, "paced IDR plus two non-IDR submits all produce output");
    require(
        serialEncoded[0].sourceFrameId == 101
            && serialEncoded[1].sourceFrameId == 102
            && serialEncoded[2].sourceFrameId == 103,
        "paced output preserves the complete frame identity chain"
    );
    require(
        serialEncoded[0].keyframe && !serialEncoded[1].keyframe && !serialEncoded[2].keyframe
            && superconnect::h264::contains_nal_type(serialEncoded[0].annexB, 5)
            && superconnect::h264::contains_nal_type(serialEncoded[1].annexB, 1)
            && superconnect::h264::contains_nal_type(serialEncoded[2].annexB, 1),
        "paced output is an IDR followed by two non-IDR access units"
    );

    superconnect::MfH264SourceEncoder burstEncoder;
    std::mutex burstMutex;
    std::condition_variable burstReady;
    bool firstOutput = false;
    bool releaseOutput = false;
    std::vector<MfH264EncodedFrame> burstEncoded;
    require(
        burstEncoder.start(config, 88, [&](MfH264EncodedFrame burstFrame) {
            std::unique_lock lock(burstMutex);
            if (!firstOutput) {
                firstOutput = true;
                burstReady.notify_all();
                burstReady.wait(lock, [&] { return releaseOutput; });
            }
            burstEncoded.push_back(std::move(burstFrame));
        }),
        "bounded burst encoder configures"
    );
    require(
        burstEncoder.submit_frame(
            ownedTexture.Get(), 1, 20'000'000, DXGI_MODE_ROTATION_IDENTITY),
        "bounded burst first frame is accepted"
    );
    {
        std::unique_lock lock(burstMutex);
        require(
            burstReady.wait_for(lock, std::chrono::seconds(2), [&] { return firstOutput; }),
            "bounded burst stalls after first output"
        );
    }
    for (std::uint64_t sourceFrameId = 2; sourceFrameId <= 6; ++sourceFrameId) {
        const auto timestamp = 20'000'000
            + static_cast<std::int64_t>(sourceFrameId - 1) * 333'333;
        require(
            burstEncoder.submit_frame(
                ownedTexture.Get(), sourceFrameId, timestamp,
                DXGI_MODE_ROTATION_IDENTITY),
            "bounded burst accepts every newest pending frame"
        );
    }
    {
        std::scoped_lock lock(burstMutex);
        releaseOutput = true;
    }
    burstReady.notify_all();
    require(burstEncoder.stop_and_drain(), "bounded burst drains and stops");
    require(burstEncoded.size() == 4, "bounded burst emits front plus newest pending frames");
    require(
        burstEncoded.front().sourceFrameId == 1
            && burstEncoded.back().sourceFrameId == 6,
        "bounded burst preserves the newest frame identity"
    );
    for (const auto& burstFrame : burstEncoded) {
        require(
            burstFrame.generation == 88 && starts_with_annex_b(burstFrame.annexB),
            "bounded burst output keeps generation and Annex-B framing"
        );
    }
    std::cout << "ok: native paced IDR -> P -> P = 3/3; BGRA -> H.264 -> MF decode PASS"
              << " (D3D driver=" << (hardware ? "hardware" : "WARP") << ")\n";
    if (com == S_OK || com == S_FALSE) CoUninitialize();
    return 0;
}

#else

int main() { return 0; }

#endif
