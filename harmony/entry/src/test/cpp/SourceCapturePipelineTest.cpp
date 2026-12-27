#include "SourceCaptureCalls.h"
#include "SourceAvcAccessUnit.h"

#include <atomic>
#include <cassert>
#include <chrono>
#include <future>
#include <iostream>
#include <thread>

namespace {
using namespace std::chrono_literals;
using superconnect::SourceCaptureCalls;
using superconnect::SourceCaptureStopWorker;

using Avc = superconnect::SourceAvcAccessUnit;
using Bytes = std::vector<uint8_t>;
using Result = Avc::Result;

void normalizeAndRetainParameters() {
    Avc parser;
    Bytes out;
    auto parse = [&](const Bytes& data, bool config, bool key) {
        return parser.annexB(data.data(), data.size(), config, key, out);
    };
    const Bytes config{0,0,1,0x67,0x42,0,0,0,1,0x68,0x43};
    const Bytes avccIdr{0,0,0,2,0x65,0x44};
    const Bytes expected{0,0,0,1,0x67,0x42,0,0,0,1,0x68,0x43,0,0,0,1,0x65,0x44};
    assert(parse(config, true, false) == Result::Configuration && out.empty());
    assert(parse(avccIdr, false, true) == Result::Frame && out == expected);
    assert(parse({0,0,1,0x65,0x44}, false, true) == Result::Frame && out == expected);
    assert(parse(expected, true, true) == Result::Frame && out == expected);
    assert(parse({0,0,1,0x67,0x42,0,0,1,0x65,0x44}, false, true) == Result::Frame && out == expected);
    assert(parse({0,0,1,0x68,0x43,0,0,1,0x65,0x44}, false, true) == Result::Frame && out == expected);
    assert(parse({0,0,0,2,0x41,0xaa}, false, false) == Result::Frame);
    assert(out == Bytes({0,0,0,1,0x41,0xaa}));
    parser.reset();
    assert(parse(avccIdr, false, true) == Result::Invalid && out.empty());
    const Bytes avcC{1,0x42,0,0x1e,0xff,0xe1,0,2,0x67,0x42,1,0,2,0x68,0x43};
    assert(parse(avcC, true, false) == Result::Configuration && out.empty());
    assert(parse(avccIdr, false, true) == Result::Frame && out == expected);
    // Never use a future SPS/PPS from the same sample to admit an earlier IDR.
    assert(parse({0,0,1,0x65,0x44,0,0,1,0x67,0x01,0,0,1,0x68,0x02},
                 false, true) == Result::Invalid && out.empty());
    assert(parse(avccIdr, false, true) == Result::Frame && out == expected);
    Bytes high = avcC;
    high[1] = 100;
    high.insert(high.end(), {0xfd,0xf8,0xf8,0});
    assert(parse(high, true, false) == Result::Configuration && out.empty());
    assert(parse(avccIdr, false, true) == Result::Frame && out == expected);
    high.back() = 1;
    assert(parse(high, true, false) == Result::Invalid && out.empty());
    high.insert(high.end(), {0,2,0x6d,0x01});
    assert(parse(high, true, false) == Result::Configuration && out.empty());
    assert(parse(avccIdr, false, true) == Result::Frame);
    assert(out == Bytes({0,0,0,1,0x67,0x42,0,0,0,1,0x6d,0x01,0,0,0,1,0x68,0x43,0,0,0,1,0x65,0x44}));
    high[1] = 66;
    assert(parse(high, true, false) == Result::Invalid && out.empty());
    high[1] = 100;
    high.push_back(0);
    assert(parse(high, true, false) == Result::Invalid && out.empty());
    assert(parse(avcC, true, false) == Result::Configuration && out.empty());
    // A truncated new configuration cannot replace the retained good parameter set.
    assert(parse({0,0,0,2,0x67,0x11,0}, true, false) == Result::Invalid && out.empty());
    assert(parse(avccIdr, false, true) == Result::Frame && out == expected);
    assert(parse(avccIdr, false, false) == Result::Invalid && out.empty());
    assert(parse({0,0,0,2,0x41,0xaa}, false, true) == Result::Invalid && out.empty());
    const Bytes ambiguous = [] {
        Bytes data(4 + 256, 0x11);
        data[0] = data[1] = data[3] = 0; data[2] = 1; data[4] = 0x41;
        return data;
    }();
    assert(parse(ambiguous, false, false) == Result::Frame);
    assert(out.size() == ambiguous.size() && out[2] == 0 && out[3] == 1 && out[4] == 0x41);
}

void malformedSamplesNeverPublish() {
    Avc parser;
    Bytes out;
    for (const Bytes& invalid : std::vector<Bytes>{
        {}, {0,0,1}, {0,0,0,0}, {0,0,1,0x41,0,0,1}, {0,0,1,0x80},
        {0,0,0,5,0x41}, {0xff,0xff,0xff,0xff,0x41}, {0,0,0,2,0x41,0x11,0},
        {1,0x42,0,0x1e,0xff,0xe1,0,2,0x67}, {1,0x42,0,0x1e,0xff,0xe1,0,1,0x68,0}
    }) {
        out = {1,2,3};
        assert(parser.annexB(invalid.data(), invalid.size(), true, false, out) == Result::Invalid);
        assert(out.empty());
    }
    Bytes overLimit(Avc::kLimit + 1, 0x11);
    assert(parser.annexB(overLimit.data(), overLimit.size(), false, false, out) == Result::Invalid);
    // Input fits, but converting its three-byte start code would exceed the wire limit.
    overLimit.resize(Avc::kLimit);
    overLimit[0] = overLimit[1] = 0; overLimit[2] = 1; overLimit[3] = 0x41;
    assert(parser.annexB(overLimit.data(), overLimit.size(), false, false, out) == Result::Invalid);
    assert(out.empty());
}

void firstEncoderErrorIsTerminal() {
    superconnect::SourceCapturePhase phase;
    assert(!phase.accepts(true) && !phase.accepts(false));
    assert(phase.select());
    assert(!phase.select());
    assert(phase.accepts(true) && !phase.accepts(false));
    assert(!phase.started());
    phase.startingCapture();
    assert(phase.started() && phase.accepts(false) && phase.accepts(true));
    phase.failedStart();
    assert(!phase.started() && !phase.accepts(false));
    phase = {};
    assert(phase.select());
}

void nestedCallbacksDrainBeforeRelease() {
    SourceCaptureCalls calls;
    assert(!calls.enter(0));
    assert(!calls.open(0));
    assert(calls.open(7));
    assert(!calls.open(8));
    std::atomic<bool> released{false};
    std::thread stop;
    {
        auto picker = calls.enter(7);
        assert(picker && !calls.enter(8));
        {
            auto selection = calls.enter(7);
            assert(selection);
            std::thread video([&] {
                auto buffer = calls.enter(7, true);
                assert(buffer && !calls.enter(7, true));
                // A nested non-video callback can still report terminal state.
                assert(calls.enter(7));
            });
            video.join();
            auto videoAgain = calls.enter(7, true);
            assert(videoAgain);
            stop = std::thread([&] {
                calls.drain();
                released.store(true);
            });
            const auto timeout = std::chrono::steady_clock::now() + 5s;
            while (calls.enter(7)) {
                assert(std::chrono::steady_clock::now() < timeout);
                std::this_thread::yield();
            }
            assert(!calls.open(8));
        }
        assert(!released.load());
    }
    stop.join();
    assert(released.load());
    assert(calls.open(8));
    assert(calls.enter(8, true));
    assert(!calls.enter(7));
    calls.drain();
}

struct PendingStops {
    std::promise<void> began;
    std::promise<void> resume;
    std::promise<void> completed;
    std::atomic<uint64_t> current{1};
    std::atomic<unsigned> releases{0};

    static void stop(void* context, uint64_t generation) {
        auto& pending = *static_cast<PendingStops*>(context);
        if (generation == 1) {
            pending.began.set_value();
            assert(pending.resume.get_future().wait_for(5s) == std::future_status::ready);
        }
        if (pending.current.load() != generation) return;
        assert(generation == 2);
        pending.releases.fetch_add(1);
        pending.completed.set_value();
    }
};

void oneWorkerAcrossRestarts() {
    PendingStops pending;
    SourceCaptureStopWorker worker;
    assert(!worker.start(nullptr, &pending));
    assert(worker.start(PendingStops::stop, &pending));
    worker.request(1);
    assert(pending.began.get_future().wait_for(5s) == std::future_status::ready);
    // A manual stop and restart finish before the earlier callback request runs.
    pending.current.store(2);
    assert(worker.start(PendingStops::stop, &pending));
    worker.request(2);
    worker.request(2);
    pending.resume.set_value();
    assert(pending.completed.get_future().wait_for(5s) == std::future_status::ready);
    worker.shutdown();
    assert(pending.releases.load() == 1);
    assert(!worker.start(PendingStops::stop, &pending));
    worker.shutdown();
}
} // namespace

int main() {
    normalizeAndRetainParameters();
    malformedSamplesNeverPublish();
    firstEncoderErrorIsTerminal();
    nestedCallbacksDrainBeforeRelease();
    oneWorkerAcrossRestarts();
    std::cout << "PASS: AVC normalization, capture call lifetime and stop worker\n";
}
