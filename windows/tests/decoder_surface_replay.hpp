#pragma once

#include "decoder_sample_replay.hpp"
#include "win/d3d11_video_renderer.hpp"
#include "win/windows_video_pipeline.hpp"

#include <windows.h>

#include <atomic>
#include <array>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <filesystem>
#include <mutex>
#include <optional>
#include <set>
#include <string>
#include <thread>
#include <vector>

namespace decoder_surface_replay {

inline superconnect::VideoConfig load_config(const std::filesystem::path& directory) {
    const auto json = decoder_sample_replay::read(
        decoder_sample_replay::config_file(directory), 64 * 1024);
    const auto width = decoder_sample_replay::number(
        decoder_sample_replay::config_field(json, "width"));
    const auto height = decoder_sample_replay::number(
        decoder_sample_replay::config_field(json, "height"));
    const auto rate = decoder_sample_replay::number(
        decoder_sample_replay::config_field(json, "refreshRate"));
    decoder_sample_replay::check(
        width > 0 && width <= 8192 && height > 0 && height <= 8192
            && rate > 0 && rate <= 240,
        "surface replay config bounds invalid");
    const auto hdr = decoder_sample_replay::config_field(json, "hdr");
    decoder_sample_replay::check(
        decoder_sample_replay::config_field(json, "codec") == "\"h264\""
            && (hdr == "\"off\"" || hdr == "false"),
        "surface replay requires H.264 SDR");
    const auto lowLatency = decoder_sample_replay::config_field(json, "lowLatency");
    decoder_sample_replay::check(
        lowLatency == "true" || lowLatency == "false",
        "surface replay lowLatency must be boolean");
    return {
        static_cast<int>(width), static_cast<int>(height), static_cast<int>(rate),
        "h264", "off", lowLatency == "true",
    };
}

inline void pump_messages() {
    MSG message{};
    while (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
}

inline std::string screen_hash(HWND window) {
    RECT client{};
    decoder_sample_replay::check(
        GetClientRect(window, &client) != FALSE,
        "surface replay cannot read client rectangle");
    const int width = client.right - client.left;
    const int height = client.bottom - client.top;
    decoder_sample_replay::check(width > 0 && height > 0, "surface replay client is empty");
    POINT origin{};
    decoder_sample_replay::check(
        ClientToScreen(window, &origin) != FALSE,
        "surface replay cannot locate client rectangle");

    HDC screen = GetDC(nullptr);
    HDC memory = screen ? CreateCompatibleDC(screen) : nullptr;
    BITMAPINFO info{};
    info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    info.bmiHeader.biWidth = width;
    info.bmiHeader.biHeight = -height;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    info.bmiHeader.biCompression = BI_RGB;
    void* pixels = nullptr;
    HBITMAP bitmap = memory
        ? CreateDIBSection(memory, &info, DIB_RGB_COLORS, &pixels, nullptr, 0)
        : nullptr;
    decoder_sample_replay::check(
        screen && memory && bitmap && pixels,
        "surface replay screen capture allocation failed");
    const auto previous = SelectObject(memory, bitmap);
    const bool copied = BitBlt(
        memory, 0, 0, width, height, screen, origin.x, origin.y,
        SRCCOPY | CAPTUREBLT) != FALSE;
    std::string bytes;
    if (copied) {
        bytes.assign(
            static_cast<const char*>(pixels),
            static_cast<std::size_t>(width) * static_cast<std::size_t>(height) * 4);
    }
    SelectObject(memory, previous);
    DeleteObject(bitmap);
    DeleteDC(memory);
    ReleaseDC(nullptr, screen);
    decoder_sample_replay::check(copied, "surface replay screen capture failed");
    return decoder_sample_replay::sha256(bytes);
}

inline std::set<std::string> decoded_hashes(
    const superconnect::VideoConfig& config,
    const std::vector<decoder_sample_replay::AccessUnit>& frames
) {
    std::set<std::string> hashes;
    superconnect::MfVideoDecoder decoder(
        {},
        [&](std::vector<std::uint8_t> pixels, const superconnect::DecoderFrameFact&) {
            hashes.insert(decoder_sample_replay::sha256(std::string(
                reinterpret_cast<const char*>(pixels.data()), pixels.size())));
            return true;
        },
        {}, {}, {});
    decoder_sample_replay::check(
        decoder.configure(config, nullptr),
        "surface replay software decoder configuration failed");
    for (const auto& frame : frames) {
        const superconnect::DecoderFrameFact fact{
            .sessionGeneration = 1,
            .generation = 1,
            .sourceFrameId = frame.frameId,
            .anchor = frame.keyframe,
            .streamEpoch = frame.epoch,
        };
        decoder_sample_replay::check(
            decoder.submit(
                std::span(
                    reinterpret_cast<const std::uint8_t*>(frame.bytes.data()),
                    frame.bytes.size()),
                frame.keyframe, fact),
            "surface replay software decoder rejected an AU");
    }
    decoder.reset();
    return hashes;
}

inline int run(const std::filesystem::path& directory) {
    try {
        const auto config = load_config(directory);
        const auto frames = decoder_sample_replay::load(directory);
        const auto sourceHashes = decoded_hashes(config, frames);
        decoder_sample_replay::check(
            sourceHashes.size() > 1,
            "surface replay sample contains no decoded pixel change");

        HWND window = CreateWindowExW(
            WS_EX_TOPMOST | WS_EX_TOOLWINDOW,
            L"STATIC", L"Superconnect receiver surface replay",
            WS_OVERLAPPEDWINDOW | WS_VISIBLE,
            48, 48, 960, 600, nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
        decoder_sample_replay::check(window != nullptr, "surface replay window creation failed");
        SetWindowPos(
            window, HWND_TOPMOST, 48, 48, 960, 600,
            SWP_NOACTIVATE | SWP_SHOWWINDOW);
        UpdateWindow(window);
        pump_messages();

        superconnect::D3D11VideoRenderer renderer;
        decoder_sample_replay::check(
            renderer.initialize(window) && renderer.configure(config.width, config.height),
            "surface replay renderer configuration failed");
        std::size_t outputs = 0;
        std::size_t acceptedSurfaces = 0;
        std::size_t presentSuccesses = 0;
        superconnect::MfVideoDecoder decoder(
            [&](ID3D11Texture2D* texture, UINT subresource,
                const superconnect::DecoderFrameFact& frame) {
                ++outputs;
                const auto result = renderer.present_texture(texture, subresource, frame.nominalRange);
                if (result.surfaceAccepted) ++acceptedSurfaces;
                if (result.presentedClientWidth > 0) ++presentSuccesses;
                return result.surfaceAccepted;
            },
            [&](std::vector<std::uint8_t> pixels, const superconnect::DecoderFrameFact& frame) {
                ++outputs;
                const auto result = renderer.present_nv12(pixels, frame.nominalRange);
                if (result.surfaceAccepted) ++acceptedSurfaces;
                if (result.presentedClientWidth > 0) ++presentSuccesses;
                return result.surfaceAccepted;
            },
            {}, {}, {});
        decoder_sample_replay::check(
            decoder.configure(config, renderer.device()),
            "surface replay hardware decoder configuration failed");

        std::set<std::string> screenHashes;
        for (const auto& frame : frames) {
            const superconnect::DecoderFrameFact fact{
                .sessionGeneration = 1,
                .generation = 1,
                .sourceFrameId = frame.frameId,
                .anchor = frame.keyframe,
                .streamEpoch = frame.epoch,
            };
            decoder_sample_replay::check(
                decoder.submit(
                    std::span(
                        reinterpret_cast<const std::uint8_t*>(frame.bytes.data()),
                        frame.bytes.size()),
                    frame.keyframe, fact),
                "surface replay hardware path rejected an AU");
            pump_messages();
            std::this_thread::sleep_for(std::chrono::milliseconds(40));
            screenHashes.insert(screen_hash(window));
        }

        decoder.reset();
        renderer.reset();
        DestroyWindow(window);
        pump_messages();
        std::cout << "surface_replay frames=" << frames.size()
                  << " decodedHashes=" << sourceHashes.size()
                  << " outputs=" << outputs
                  << " acceptedSurfaces=" << acceptedSurfaces
                  << " presentSuccesses=" << presentSuccesses
                  << " screenHashes=" << screenHashes.size() << '\n';
        decoder_sample_replay::check(outputs == frames.size(), "surface replay lost decoder output");
        decoder_sample_replay::check(
            acceptedSurfaces == outputs,
            "surface replay rejected a decoded surface");
        decoder_sample_replay::check(
            presentSuccesses > 0,
            "surface replay never completed Present(S_OK)");
        decoder_sample_replay::check(
            screenHashes.size() > 1,
            "surface replay retained one visible image across changing decoded frames");
        std::cout << "REPLAY_VISIBLE_SURFACE_CHANGE=1\n";
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "SURFACE_REPLAY_ERROR: " << error.what() << '\n';
        return 1;
    }
}

inline int run_pipeline(const std::filesystem::path& directory) {
    try {
        const auto config = load_config(directory);
        const auto frames = decoder_sample_replay::load(directory);
        const auto sourceHashes = decoded_hashes(config, frames);
        decoder_sample_replay::check(
            sourceHashes.size() > 1,
            "pipeline replay sample contains no decoded pixel change");

        HWND window = CreateWindowExW(
            WS_EX_TOPMOST | WS_EX_TOOLWINDOW,
            L"STATIC", L"Superconnect receiver pipeline replay",
            WS_OVERLAPPEDWINDOW | WS_VISIBLE,
            48, 48, 960, 600, nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
        decoder_sample_replay::check(window != nullptr, "pipeline replay window creation failed");
        SetWindowPos(
            window, HWND_TOPMOST, 48, 48, 960, 600,
            SWP_NOACTIVATE | SWP_SHOWWINDOW);
        UpdateWindow(window);
        pump_messages();

        struct Observation final {
            std::mutex mutex;
            std::condition_variable changed;
            std::uint64_t session = 0;
            std::optional<ScReceiverProgressSnapshotV1> snapshot;
        } observed;
        std::atomic<std::size_t> keyframeRequests = 0;
        std::atomic<std::size_t> outputPathReports = 0;
        superconnect::WindowsVideoPipeline pipeline(
            window,
            [&keyframeRequests](std::uint64_t) { ++keyframeRequests; },
            {},
            [&observed](std::uint64_t session, const ScReceiverProgressSnapshotV1& value) {
                {
                    std::scoped_lock lock(observed.mutex);
                    observed.session = session;
                    observed.snapshot = value;
                }
                observed.changed.notify_all();
            },
            {}, {},
            [&outputPathReports](std::uint64_t, bool) {
                ++outputPathReports;
            });
        std::vector<std::size_t> sessionScreenHashCounts;
        std::vector<bool> sessionGeometry;
        std::array<std::uint64_t, SC_RECEIVER_PROGRESS_TRANSITION_COUNT> priorStageCounts{};
        for (std::uint64_t pass = 0; pass < 2; ++pass) {
            const std::uint64_t sessionGeneration = 17 + pass;
            {
                std::scoped_lock lock(observed.mutex);
                observed.session = 0;
                observed.snapshot.reset();
            }
            pipeline.configure(sessionGeneration, config);
            // Match the product's first media-sized WM_SIZE without repeated resizes.
            pipeline.resize();
            std::set<std::string> screenHashes;
            for (std::size_t index = 0; index < frames.size(); ++index) {
                const auto& frame = frames[index];
                pipeline.submit(
                    sessionGeneration,
                    std::vector<std::uint8_t>(frame.bytes.begin(), frame.bytes.end()),
                    frame.keyframe, frame.frameId, frame.epoch);
                {
                    std::unique_lock lock(observed.mutex);
                    const bool completed = observed.changed.wait_for(
                        lock, std::chrono::seconds(3),
                        [&observed, index, sessionGeneration] {
                            if (!observed.snapshot || observed.session != sessionGeneration) {
                                return false;
                            }
                            const auto& value = *observed.snapshot;
                            return value.phase == SC_RECEIVER_PROGRESS_PHASE_FATAL
                                || value.stage_counts[SC_RECEIVER_PROGRESS_TRANSITION_COUNT - 1]
                                    >= index + 1;
                        });
                    decoder_sample_replay::check(
                        completed,
                        "pipeline replay timed out before render observation");
                    decoder_sample_replay::check(
                        observed.snapshot->phase != SC_RECEIVER_PROGRESS_PHASE_FATAL,
                        "pipeline replay reached fatal progress");
                }
                pump_messages();
                std::this_thread::sleep_for(std::chrono::milliseconds(40));
                screenHashes.insert(screen_hash(window));
            }
            std::optional<ScReceiverProgressSnapshotV1> finalSnapshot;
            {
                std::scoped_lock lock(observed.mutex);
                finalSnapshot = observed.snapshot;
            }
            decoder_sample_replay::check(
                finalSnapshot.has_value(),
                "pipeline replay has no progress");
            std::cout << "pipeline_session=" << sessionGeneration
                      << " phase=" << finalSnapshot->phase
                      << " stages=";
            for (std::size_t index = 0;
                 index < SC_RECEIVER_PROGRESS_TRANSITION_COUNT; ++index) {
                if (index != 0) std::cout << ',';
                std::cout << finalSnapshot->stage_counts[index];
            }
            std::cout << " screenHashes=" << screenHashes.size()
                      << " keyframeRequests=" << keyframeRequests.load() << '\n';
            for (std::size_t index = 0;
                 index < SC_RECEIVER_PROGRESS_TRANSITION_COUNT; ++index) {
                decoder_sample_replay::check(
                    finalSnapshot->stage_counts[index] >= priorStageCounts[index]
                        && finalSnapshot->stage_counts[index] - priorStageCounts[index]
                            == frames.size(),
                    "pipeline replay did not advance every receiver stage by one session");
                priorStageCounts[index] = finalSnapshot->stage_counts[index];
            }
            sessionScreenHashCounts.push_back(screenHashes.size());
            sessionGeometry.push_back(pipeline.input_geometry_current(
                sessionGeneration, config.width, config.height));
        }
        pipeline.stop();
        DestroyWindow(window);
        pump_messages();
        std::cout << "pipeline_surface_replay sessions=2 framesPerSession=" << frames.size()
                  << " decodedHashes=" << sourceHashes.size()
                  << " screenHashes=" << sessionScreenHashCounts[0]
                  << ',' << sessionScreenHashCounts[1]
                  << " keyframeRequests=" << keyframeRequests.load()
                  << " outputPathReports=" << outputPathReports.load()
                  << " geometryCurrent=" << sessionGeometry[0]
                  << ',' << sessionGeometry[1] << '\n';
        decoder_sample_replay::check(
            keyframeRequests.load() == 0,
            "pipeline replay requested unexpected recovery");
        decoder_sample_replay::check(
            outputPathReports.load() > 0,
            "pipeline replay never identified its decoder output path");
        decoder_sample_replay::check(
            sessionGeometry[0] && sessionGeometry[1],
            "pipeline replay never completed Present(S_OK) geometry in each session");
        for (const auto count : sessionScreenHashCounts) {
            decoder_sample_replay::check(
                count > 1,
                "pipeline replay retained one visible image across changing decoded frames");
        }
        std::cout << "REPLAY_PIPELINE_VISIBLE_CHANGE=1\n";
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "PIPELINE_REPLAY_ERROR: " << error.what() << '\n';
        return 1;
    }
}

inline int run_pipeline_bootstrap_burst(const std::filesystem::path& directory) {
    try {
        const auto config = load_config(directory);
        const auto frames = decoder_sample_replay::load(directory);
        constexpr std::size_t kBootstrapFrames = 16;
        decoder_sample_replay::check(
            frames.size() >= kBootstrapFrames && frames.front().keyframe,
            "bootstrap replay requires one IDR plus fifteen ordered AUs");

        HWND window = CreateWindowExW(
            WS_EX_TOPMOST | WS_EX_TOOLWINDOW,
            L"STATIC", L"Superconnect receiver bootstrap replay",
            WS_OVERLAPPEDWINDOW | WS_VISIBLE,
            48, 48, 960, 600, nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
        decoder_sample_replay::check(window != nullptr, "bootstrap replay window creation failed");
        SetWindowPos(
            window, HWND_TOPMOST, 48, 48, 960, 600,
            SWP_NOACTIVATE | SWP_SHOWWINDOW);
        UpdateWindow(window);
        pump_messages();

        struct Observation final {
            std::mutex mutex;
            std::condition_variable changed;
            std::optional<ScReceiverProgressSnapshotV1> snapshot;
        } observed;
        std::atomic<std::size_t> keyframeRequests = 0;
        constexpr std::uint64_t kSessionGeneration = 31;
        superconnect::WindowsVideoPipeline pipeline(
            window,
            [&keyframeRequests, &observed](std::uint64_t) {
                ++keyframeRequests;
                observed.changed.notify_all();
            },
            {},
            [&observed](std::uint64_t session, const ScReceiverProgressSnapshotV1& value) {
                if (session != kSessionGeneration) return;
                {
                    std::scoped_lock lock(observed.mutex);
                    observed.snapshot = value;
                }
                observed.changed.notify_all();
            },
            {}, {}, {});
        pipeline.configure(kSessionGeneration, config);
        pipeline.resize();
        for (std::size_t index = 0; index < kBootstrapFrames; ++index) {
            const auto& frame = frames[index];
            pipeline.submit(
                kSessionGeneration,
                std::vector<std::uint8_t>(frame.bytes.begin(), frame.bytes.end()),
                frame.keyframe, frame.frameId, frame.epoch);
        }

        {
            std::unique_lock lock(observed.mutex);
            static_cast<void>(observed.changed.wait_for(
                lock, std::chrono::seconds(5), [&observed, &keyframeRequests] {
                    return keyframeRequests.load() != 0
                        || (observed.snapshot
                            && observed.snapshot->stage_counts[
                                SC_RECEIVER_PROGRESS_TRANSITION_COUNT - 1]
                                >= kBootstrapFrames);
                }));
        }
        std::optional<ScReceiverProgressSnapshotV1> finalSnapshot;
        {
            std::scoped_lock lock(observed.mutex);
            finalSnapshot = observed.snapshot;
        }
        pipeline.stop();
        DestroyWindow(window);
        pump_messages();
        std::cout << "pipeline_bootstrap_burst frames=" << kBootstrapFrames
                  << " keyframeRequests=" << keyframeRequests.load()
                  << " stages=";
        for (std::size_t index = 0;
             index < SC_RECEIVER_PROGRESS_TRANSITION_COUNT; ++index) {
            if (index != 0) std::cout << ',';
            std::cout << (finalSnapshot ? finalSnapshot->stage_counts[index] : 0);
        }
        std::cout << '\n';
        decoder_sample_replay::check(
            keyframeRequests.load() == 0,
            "bootstrap burst discarded its dependency chain and requested recovery");
        decoder_sample_replay::check(
            finalSnapshot.has_value(),
            "bootstrap burst has no receiver progress");
        for (std::size_t index = 0;
             index < SC_RECEIVER_PROGRESS_TRANSITION_COUNT; ++index) {
            decoder_sample_replay::check(
                finalSnapshot->stage_counts[index] == kBootstrapFrames,
                "bootstrap burst did not complete every receiver stage");
        }
        std::cout << "REPLAY_PIPELINE_BOOTSTRAP_BURST=1\n";
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "PIPELINE_BOOTSTRAP_ERROR: " << error.what() << '\n';
        return 1;
    }
}

}  // namespace decoder_surface_replay
