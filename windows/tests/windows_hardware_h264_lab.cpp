#ifdef _WIN32

#include "win/h264_annex_b.hpp"
#include "win/mf_h264_source_encoder.hpp"
#include "win/windows_source_capture_device.hpp"

#include <d3d10.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <iostream>
#include <mutex>
#include <optional>
#include <stdexcept>
#include <thread>
#include <vector>

namespace superconnect::windows_android_lab {
namespace {
using Microsoft::WRL::ComPtr;
using Path = MfH264EncoderReport::Path;
using namespace std::chrono_literals;
using Clock = std::chrono::steady_clock;
constexpr UINT width = 640, height = 360;

void check(bool valid, const char* message) {
    if (!valid) throw std::runtime_error(message);
}

ComPtr<ID3D11Texture2D> fixture(bool software) {
    ComPtr<ID3D11Device> device;
    ComPtr<ID3D11DeviceContext> context;
    if (software) {
        check(SUCCEEDED(D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_WARP, nullptr,
            D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0, D3D11_SDK_VERSION,
            &device, nullptr, &context)), "WARP unavailable");
        ComPtr<ID3D10Multithread> multi;
        if (SUCCEEDED(device.As(&multi))) multi->SetMultithreadProtected(TRUE);
    } else {
        check(create_windows_source_capture_device(device, context), "hardware D3D11 unavailable");
    }
    D3D11_TEXTURE2D_DESC desc{};
    desc.Width = width;
    desc.Height = height;
    desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    desc.MipLevels = desc.ArraySize = desc.SampleDesc.Count = 1;
    desc.Usage = D3D11_USAGE_DEFAULT;
    std::vector<std::uint32_t> pixels(width * height);
    for (UINT y = 0; y < height; ++y) {
        for (UINT x = 0; x < width; ++x)
            pixels[y * width + x] = x < width / 2 ? 0xFF204880U : 0xFF82AB02U;
    }
    D3D11_SUBRESOURCE_DATA data{pixels.data(), width * 4, 0};
    ComPtr<ID3D11Texture2D> texture;
    check(SUCCEEDED(device->CreateTexture2D(&desc, &data, &texture)), "fixture texture creation failed");
    return texture;
}

void trial(std::uint64_t generation, bool preferHardware, unsigned switchAt,
           ID3D11Texture2D* gpu, ID3D11Texture2D* warp, bool cancelLast = false) {
    std::mutex mutex;
    std::condition_variable changed;
    std::optional<MfH264EncodedFrame> delivered;
    std::atomic<bool> terminal = false, duplicate = false;
    std::atomic<unsigned> hardware = 0, software = 0, fallback = 0, drained = 0, outputs = 0;
    MfH264SourceEncoderConfig config{};
    config.width = width;
    config.height = height;
    config.preferHardware = preferHardware;
    config.onEncoderPath = [&](const MfH264EncoderReport& path) {
        std::cout << "ENCODER generation=" << generation << " stage=" << path.stage
                  << " status=0x" << std::hex << static_cast<DWORD>(path.status) << std::dec << std::endl;
        if (path.path == Path::hardware) ++hardware;
        if (path.path == Path::software) ++software;
        if (path.path == Path::fallback) ++fallback;
        if (path.path == Path::drainComplete) ++drained;
        if (generation == 4) throw std::runtime_error("simulated diagnostic fault");
    };

    MfH264SourceEncoder encoder;
    check(encoder.start(config, generation, [&](MfH264EncodedFrame frame) {
        std::scoped_lock lock(mutex);
        if (delivered) duplicate = true;
        delivered = std::move(frame);
        ++outputs;
        changed.notify_all();
    }, [&](auto) { terminal = true; changed.notify_all(); }), "start failed");
    constexpr unsigned trials = 24;
    constexpr std::int64_t step = 166667;
    unsigned idr = 0;
    for (unsigned i = 1; i <= trials; ++i) {
        auto* texture = switchAt && i >= switchAt ? warp : gpu;
        if (i == 7 || i == 19) check(encoder.request_keyframe(), "force IDR queue failed");
        check(encoder.submit_frame(texture, i, step * i, DXGI_MODE_ROTATION_IDENTITY),
              "serial frame was not accepted");
        if (cancelLast && i == trials) break;
        std::unique_lock lock(mutex);
        check(changed.wait_for(lock, 3s, [&] { return delivered || terminal; }),
              "serial encoder output deadline");
        check(delivered && !duplicate && !terminal, "invalid encoder callback");
        auto frame = std::move(*delivered);
        delivered.reset();
        lock.unlock();
        check(frame.generation == generation && frame.sourceFrameId == i
              && frame.timestamp100ns == step * (i - 1), "encoder identity or timestamp drift");
        if (frame.keyframe) {
            check(h264::has_parameter_sets_before_idr(frame.annexB), "SPS/PPS missing before IDR");
            ++idr;
        }
        if (i == 1 || i == 7 || i == 19 || i == switchAt)
            check(frame.keyframe, "requested or fallback IDR missing");
    }
    const auto start = Clock::now();
    check(encoder.stop_and_drain(), "encoder stop failed");
    const auto stopMs = std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - start).count();
    const auto count = outputs.load();
    std::this_thread::sleep_for(50ms);
    check(count == outputs && !terminal && !duplicate && stopMs < 2000, "drain or stop fence failed");
    check(count == trials, "delayed output mismatch");
    std::cout << "TRIAL generation=" << generation << " hardware=" << hardware
              << " software=" << software << " fallback=" << fallback << " drained=" << drained
              << " outputs=" << count << " idr=" << idr << " stopMs=" << stopMs << std::endl;
    if (!preferHardware) {
        check(software == 1 && !hardware && !fallback, "explicit software path not honored");
    } else if (switchAt == 1) {
        check(!hardware && fallback == 1, "WARP must select software fallback");
    } else {
        check(hardware == 1 && fallback == (switchAt ? 1U : 0U),
              "hardware path or adapter loss fallback not observed");
        if (!switchAt) check(drained == 1, "hardware drain completion missing");
    }
}
}  // namespace

int check_hardware_encoder() {
    const auto gpu = fixture(false);
    const auto warp = fixture(true);
    trial(1, true, 0, gpu.Get(), warp.Get());
    trial(2, true, 12, gpu.Get(), warp.Get());
    trial(3, true, 1, gpu.Get(), warp.Get());
    trial(4, false, 0, gpu.Get(), warp.Get());
    trial(5, true, 0, gpu.Get(), warp.Get(), true);
    std::cout << "PASS synthetic-only encoder serial=1 forcedIDR=1 stop=1 fallback=1" << std::endl;
    return 0;
}
}  // namespace superconnect::windows_android_lab
#endif
