#include <winsock2.h>

#include "win/windows_mirror_window.hpp"
#include "core/rust_receiver_presentation.hpp"
#include "decoder_surface_replay.hpp"

#include <objbase.h>

#include <array>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <iostream>
#include <memory>
#include <mutex>
#include <optional>
#include <set>
#include <string_view>

namespace {

using namespace superconnect;

void apply_session_start(
    RustReceiverPresentation& presentation,
    std::uint64_t generation,
    const VideoConfig& config
) {
    const std::array events{
        ReceiverPresentationEvent{ReceiverPresentationFact::listenerListening},
        ReceiverPresentationEvent{ReceiverPresentationFact::admissionAccepted, generation},
        ReceiverPresentationEvent{ReceiverPresentationFact::sessionReady, generation},
        ReceiverPresentationEvent{
            ReceiverPresentationFact::mediaConfigured,
            generation,
            static_cast<std::uint32_t>(config.width),
            static_cast<std::uint32_t>(config.height),
        },
    };
    for (const auto& event : events) {
        decoder_sample_replay::check(
            presentation.apply(event).accepted,
            "product mirror rejected session setup"
        );
    }
}

}  // namespace

int main(int argc, char** argv) {
    if (argc != 2) {
        std::cerr << "Usage: windows_product_mirror_pipeline_tests SAMPLE_DIRECTORY\n";
        return 2;
    }
    const HRESULT com = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    if (FAILED(com)) return 3;
    try {
        const auto config = decoder_surface_replay::load_config(argv[1]);
        const auto frames = decoder_sample_replay::load(argv[1]);
        const auto sourceHashes = decoder_surface_replay::decoded_hashes(config, frames);
        decoder_sample_replay::check(
            sourceHashes.size() > 1,
            "product mirror sample contains no decoded pixel change"
        );

        std::unique_ptr<WindowsInputOwnershipHost> input;
        std::unique_ptr<WindowsReceiverServer> server;
        std::atomic<HWND> consentOwner{nullptr};
        auto presentation = std::make_unique<RustReceiverPresentation>(true);
        WindowsSessionInspectorMailbox inspector;
        WindowsMirrorWindow mirror;
        std::mutex eventMutex;
        std::deque<ReceiverPresentationEvent> presentationEvents;
        std::mutex progressMutex;
        std::condition_variable progressChanged;
        std::optional<ScReceiverProgressSnapshotV1> progress;
        std::uint64_t progressSession = 0;
        std::atomic<std::size_t> keyframeRequests = 0;
        std::atomic<std::size_t> outputPathReports = 0;
        // The pipeline is declared after every callback target so its destructor stops and joins
        // the worker before stack unwinding can destroy state captured by those callbacks.
        std::unique_ptr<WindowsVideoPipeline> video;

        decoder_sample_replay::check(
            presentation->available(),
            "product mirror presentation owner unavailable"
        );
        decoder_sample_replay::check(
            mirror.create(
                [&] {
                    return WindowsReceiverRuntimeContext{
                        input, server, video, presentation,
                        mirror.window_owner(), consentOwner, inspector, {},
                    };
                },
                [] {}
            ),
            "product mirror HWND creation failed"
        );
        mirror.show();
        decoder_surface_replay::pump_messages();

        video = std::make_unique<WindowsVideoPipeline>(
            mirror.hwnd(),
            [&](std::uint64_t) { ++keyframeRequests; },
            [&](std::uint64_t generation, const ReceiverProgressProjection& value) {
                std::scoped_lock lock(eventMutex);
                presentationEvents.push_back({
                    .fact = ReceiverPresentationFact::mediaProgress,
                    .generation = generation,
                    .first = static_cast<std::uint32_t>(value.phase),
                    .second = static_cast<std::uint32_t>(value.bottleneck),
                    .third = static_cast<std::uint32_t>(value.fatalReason),
                    .revision = value.revision,
                });
            },
            [&](std::uint64_t generation, const ScReceiverProgressSnapshotV1& value) {
                {
                    std::scoped_lock lock(progressMutex);
                    progressSession = generation;
                    progress = value;
                }
                progressChanged.notify_all();
            },
            [](std::uint64_t, std::uint64_t,
               const ScReceiverProgressSnapshotV1&, bool) {},
            [](std::uint64_t, const ReceiverMediaRecoveryIdentity&,
               ReceiverMediaRecoveryStage) {},
            [&](std::uint64_t generation, bool zeroCopy) {
                ++outputPathReports;
                std::scoped_lock lock(eventMutex);
                presentationEvents.push_back({
                    .fact = zeroCopy
                        ? ReceiverPresentationFact::mediaHealthy
                        : ReceiverPresentationFact::mediaDegraded,
                    .generation = generation,
                    .flag = zeroCopy,
                    .reason = zeroCopy
                        ? ReceiverPresentationReason::none
                        : ReceiverPresentationReason::softwareVideoPath,
                });
            }
        );

        const auto drain_presentation = [&] {
            std::deque<ReceiverPresentationEvent> events;
            {
                std::scoped_lock lock(eventMutex);
                events.swap(presentationEvents);
            }
            for (const auto& event : events) {
                decoder_sample_replay::check(
                    presentation->apply(event).accepted,
                    "product mirror rejected pipeline presentation fact"
                );
            }
            mirror.refresh();
            decoder_surface_replay::pump_messages();
        };

        std::array<std::size_t, 2> screenHashCounts{};
        for (std::size_t pass = 0; pass < screenHashCounts.size(); ++pass) {
            const std::uint64_t sessionGeneration = 41 + pass;
            presentation = std::make_unique<RustReceiverPresentation>(true);
            decoder_sample_replay::check(
                presentation->available(),
                "replacement presentation owner unavailable"
            );
            apply_session_start(*presentation, sessionGeneration, config);
            mirror.refresh();
            decoder_surface_replay::pump_messages();
            {
                std::scoped_lock lock(progressMutex);
                progress.reset();
                progressSession = 0;
            }
            video->configure(sessionGeneration, config);
            video->resize();
            std::set<std::string> screenHashes;
            for (std::size_t index = 0; index < frames.size(); ++index) {
                const auto& frame = frames[index];
                video->submit(
                    sessionGeneration,
                    std::vector<std::uint8_t>(frame.bytes.begin(), frame.bytes.end()),
                    frame.keyframe,
                    frame.frameId,
                    frame.epoch
                );
                {
                    std::unique_lock lock(progressMutex);
                    const auto expectedRenderCount =
                        pass * frames.size() + index + 1;
                    const bool completed = progressChanged.wait_for(
                        lock,
                        std::chrono::seconds(3),
                        [&] {
                            return progressSession == sessionGeneration
                                && progress
                                && (progress->phase == SC_RECEIVER_PROGRESS_PHASE_FATAL
                                    || progress->stage_counts[
                                        SC_RECEIVER_PROGRESS_TRANSITION_COUNT - 1]
                                        >= expectedRenderCount);
                        }
                    );
                    decoder_sample_replay::check(
                        completed,
                        "product mirror timed out before render observation"
                    );
                    decoder_sample_replay::check(
                        progress->phase != SC_RECEIVER_PROGRESS_PHASE_FATAL,
                        "product mirror reached fatal media progress"
                    );
                }
                drain_presentation();
                std::this_thread::sleep_for(std::chrono::milliseconds(40));
                screenHashes.insert(decoder_surface_replay::screen_hash(mirror.hwnd()));
            }
            screenHashCounts[pass] = screenHashes.size();
            decoder_sample_replay::check(
                screenHashCounts[pass] > 1,
                "product mirror retained one visible image across changing decoded frames"
            );
        }

        video->stop();
        video.reset();
        mirror.destroy();
        decoder_surface_replay::pump_messages();
        decoder_sample_replay::check(
            keyframeRequests.load() == 0,
            "product mirror requested unexpected recovery"
        );
        decoder_sample_replay::check(
            outputPathReports.load() > 0,
            "product mirror never reported decoder output ownership"
        );
        std::cout << "product_mirror_pipeline sessions=2 framesPerSession="
                  << frames.size() << " decodedHashes=" << sourceHashes.size()
                  << " screenHashes=" << screenHashCounts[0] << ',' << screenHashCounts[1]
                  << " keyframeRequests=" << keyframeRequests.load()
                  << " outputPathReports=" << outputPathReports.load() << '\n';
        std::cout << "PRODUCT_MIRROR_PIPELINE_VISIBLE_CHANGE=1\n";
        if (com == S_OK || com == S_FALSE) CoUninitialize();
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "PRODUCT_MIRROR_PIPELINE_ERROR: " << error.what() << '\n';
        if (com == S_OK || com == S_FALSE) CoUninitialize();
        return 1;
    }
}
