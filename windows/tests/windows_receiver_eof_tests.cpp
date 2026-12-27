#ifndef NOMINMAX
#define NOMINMAX
#endif
#include "decoder_surface_replay.hpp"

#include <objbase.h>
#include <algorithm>
#include <chrono>
#include <condition_variable>
#include <iostream>
#include <map>
#include <memory>
#include <mutex>

namespace {
using namespace superconnect;
using namespace std::chrono_literals;
using decoder_sample_replay::check;

struct Window final {
    HWND value = CreateWindowExW(WS_EX_TOOLWINDOW, L"STATIC", L"Superconnect EOF fixture",
        WS_OVERLAPPEDWINDOW | WS_VISIBLE, 60, 60, 640, 360,
        nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
    ~Window() { if (value) DestroyWindow(value); }
};

template<class Predicate>
bool wait_with_messages(std::condition_variable& changed, std::unique_lock<std::mutex>& lock,
                        std::chrono::milliseconds timeout, Predicate predicate) {
    const auto deadline = std::chrono::steady_clock::now() + timeout;
    while (!predicate()) {
        if (std::chrono::steady_clock::now() >= deadline) return false;
        changed.wait_until(lock, std::min(deadline, std::chrono::steady_clock::now() + 10ms));
        lock.unlock();
        decoder_surface_replay::pump_messages();
        lock.lock();
    }
    return true;
}
}

int main(int argc, char** argv) {
    if (argc != 2) {
        std::cout << "SKIP: pass an explicitly generated synthetic H264 sample directory\n";
        return 77;
    }
    const HRESULT com = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    if (FAILED(com)) return 3;
    try {
        const auto config = decoder_surface_replay::load_config(argv[1]);
        const auto frames = decoder_sample_replay::load(argv[1]);
        check(!frames.empty() && frames.front().keyframe, "sample must begin with a real IDR");
        Window window;
        check(window.value != nullptr, "owned fixture window creation failed");
        decoder_surface_replay::pump_messages();
        std::mutex mutex;
        std::condition_variable changed;
        bool gateReached = false;
        bool releaseGate = false;
        bool gateTimedOut = false;
        std::uint64_t retiredRenderCount = 0;
        std::uint64_t replacementRenderCount = 0;
        std::map<std::uint64_t, std::uint64_t> reconnectRenderCounts;
        bool fatal = false;
        std::size_t keyframeRequests = 0;
        // The native worker is last: its destructor joins before callback
        // targets disappear, including when a requirement throws.
        auto pipeline = std::make_unique<WindowsVideoPipeline>(window.value,
            [&](std::uint64_t) { std::scoped_lock lock(mutex); ++keyframeRequests; },
            std::function<void(std::uint64_t, const ReceiverProgressProjection&)>{},
            [&](std::uint64_t generation, const ScReceiverProgressSnapshotV1& value) {
                std::unique_lock lock(mutex);
                const auto rendered = value.stage_counts[SC_RECEIVER_PROGRESS_TRANSITION_COUNT - 1];
                if (generation == 41) retiredRenderCount = std::max(retiredRenderCount, rendered);
                if (generation == 42) replacementRenderCount = std::max(replacementRenderCount, rendered);
                if (generation >= 43 && generation <= 50)
                    reconnectRenderCounts[generation] = std::max(reconnectRenderCounts[generation], rendered);
                fatal = fatal || value.phase == SC_RECEIVER_PROGRESS_PHASE_FATAL;
                // Pause only after the actual MF transform accepts the frame,
                // but before its output reaches the renderer. No fake decoder.
                if (generation == 41 && value.stage_counts[1] > 0 && rendered == 0 && !gateReached) {
                    gateReached = true;
                    changed.notify_all();
                    gateTimedOut = !changed.wait_for(lock, 10s, [&] { return releaseGate; });
                }
                changed.notify_all();
            },
            std::function<void(std::uint64_t, std::uint64_t,
                const ScReceiverProgressSnapshotV1&, bool)>{},
            WindowsVideoPipeline::RecoveryStageCallback{},
            std::function<void(std::uint64_t, bool)>{});
        const auto submit = [&](std::uint64_t generation, std::size_t index) {
            const auto& frame = frames[index];
            pipeline->submit(generation,
                std::vector<std::uint8_t>(frame.bytes.begin(), frame.bytes.end()),
                frame.keyframe, frame.frameId, frame.epoch);
        };
        pipeline->configure(41, config);
        submit(41, 0);
        {
            std::unique_lock lock(mutex);
            check(wait_with_messages(changed, lock, 5s, [&] { return gateReached || fatal; })
                && gateReached && !fatal, "actual decoder did not reach the pre-output gate");
        }
        check(pipeline->end_session(41), "active EOF did not fence the media session");
        check(!pipeline->input_geometry_current(41, config.width, config.height),
            "retired session kept usable input geometry");
        submit(41, 0); // A late old AU must be discarded even if it is an IDR.
        pipeline->configure(41, config);
        check(!pipeline->end_session(41), "late configuration revived a closed session");
        pipeline->configure(42, config);
        submit(42, 0);
        check(!pipeline->end_session(41), "late EOF cancelled the replacement session");
        {
            std::scoped_lock lock(mutex);
            releaseGate = true;
        }
        changed.notify_all();
        {
            std::unique_lock lock(mutex);
            check(wait_with_messages(changed, lock, 5s, [&] { return replacementRenderCount > 0 || fatal; })
                && replacementRenderCount > 0 && !fatal && !gateTimedOut,
                "replacement session did not render after the retired output drained");
            check(retiredRenderCount == 0, "an old decoded frame rendered after EOF");
        }
        // Continue the replacement's real dependency chain, independently of
        // the previous transform and its queued output.
        for (std::size_t index = 1; index < frames.size(); ++index) {
            submit(42, index);
            std::unique_lock lock(mutex);
            check(wait_with_messages(changed, lock, 3s, [&] {
                return replacementRenderCount >= index + 1 || fatal;
            }) && replacementRenderCount >= index + 1 && !fatal,
                "replacement frame sequence stalled");
        }
        check(pipeline->end_session(42), "replacement EOF was not accepted");
        check(!pipeline->input_geometry_current(42, config.width, config.height),
            "replacement geometry survived EOF");
        // Recreate the flip-model swap chain on this same owned HWND. The
        // previous decoder and deferred D3D references must drain each time.
        for (std::uint64_t generation = 43; generation <= 50; ++generation) {
            pipeline->configure(generation, config);
            std::uint64_t beforeRender = 0;
            {
                std::scoped_lock lock(mutex);
                beforeRender = reconnectRenderCounts[generation];
            }
            check(!pipeline->end_session(generation - 1), "old close crossed a reconnect");
            submit(generation, 0);
            {
                std::unique_lock lock(mutex);
                check(wait_with_messages(changed, lock, 3s, [&] {
                    return reconnectRenderCounts[generation] > beforeRender || fatal;
                }) && reconnectRenderCounts[generation] > beforeRender && !fatal,
                    "same-window reconnect failed to render");
            }
            check(pipeline->end_session(generation), "reconnected session did not close");
        }
        pipeline->stop();
        pipeline.reset();
        {
            std::scoped_lock lock(mutex);
            check(!fatal && !gateTimedOut && retiredRenderCount == 0,
                "late worker activity changed the retired session");
            check(keyframeRequests == 0, "old work requested recovery on the new peer");
            std::cout << "receiver_eof retiredRendered=" << retiredRenderCount
                << " replacementRendered=" << replacementRenderCount
                << " lateConfigRejected=1 staleEofRejected=1 keyframeRequests="
                << keyframeRequests << " reconnects=8 desktopRead=0\n";
        }
        if (SUCCEEDED(com)) CoUninitialize();
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "RECEIVER_EOF_ERROR: " << error.what() << '\n';
        if (SUCCEEDED(com)) CoUninitialize();
        return 1;
    }
}
