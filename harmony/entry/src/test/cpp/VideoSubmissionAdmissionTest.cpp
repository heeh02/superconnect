#include "video_submission_admission.h"

#include <cstdio>
#include <cstdlib>

namespace {

using superconnect::DecidePushAccessUnit;
using superconnect::DecoderPendingBudget;
using superconnect::PendingBudgetForMode;
using superconnect::PushAccessUnitResult;

void Require(bool condition, const char* message) {
    if (!condition) {
        std::fprintf(stderr, "Video submission admission failed: %s\n", message);
        std::exit(1);
    }
}

}  // namespace

int main() {
    const DecoderPendingBudget lowLatency = PendingBudgetForMode(true);
    Require(lowLatency.maxPending == 3, "low-latency mode allows a bounded three-AU jitter bubble");
    Require(lowLatency.maxAgeUs == 50'000, "low-latency mode has a 50ms hard pending age");
    Require(lowLatency.maxDecodeInFlight == 3, "low-latency mode permits three codec submissions");

    const DecoderPendingBudget reliable = PendingBudgetForMode(false);
    Require(reliable.maxPending == 8, "reliable mode retains the eight-AU jitter bubble");
    Require(reliable.maxAgeUs == 75'000, "reliable mode retains the 75ms hard pending age");
    Require(reliable.maxDecodeInFlight == 4, "reliable mode retains four codec submissions");

    Require(static_cast<int>(PushAccessUnitResult::Accepted) == 0, "accepted result code");
    Require(static_cast<int>(PushAccessUnitResult::DroppedAwaitingKeyframe) == 1,
            "awaiting-keyframe result code");
    Require(static_cast<int>(PushAccessUnitResult::DecoderNotReady) == 2,
            "decoder-not-ready result code");
    Require(static_cast<int>(PushAccessUnitResult::InputFailure) == 3,
            "input-failure result code");
    Require(static_cast<int>(PushAccessUnitResult::Backlog) == 4, "backlog result code");

    const auto notReady = DecidePushAccessUnit(false, true, true, false);
    Require(notReady.result == PushAccessUnitResult::DecoderNotReady,
            "unconfigured IDR is rejected");
    Require(!notReady.enqueue && !notReady.clearPending && !notReady.notifyNeedKeyframe,
            "unconfigured IDR has no decoder side effects");

    const auto awaitingP = DecidePushAccessUnit(true, true, false, false);
    Require(awaitingP.result == PushAccessUnitResult::DroppedAwaitingKeyframe,
            "orphan P-frame is rejected");
    Require(!awaitingP.enqueue && awaitingP.awaitingKeyframeAfter,
            "orphan P-frame keeps keyframe gate armed");

    const auto idr = DecidePushAccessUnit(true, true, true, true);
    Require(idr.result == PushAccessUnitResult::Accepted && idr.enqueue,
            "valid IDR enters ordered pending queue");
    Require(idr.clearPending && !idr.awaitingKeyframeAfter,
            "valid IDR replaces stale GOP and opens gate");

    const auto backlog = DecidePushAccessUnit(true, false, false, true);
    Require(backlog.result == PushAccessUnitResult::Backlog && !backlog.enqueue,
            "backlog rejects the overflowing P-frame");
    Require(backlog.clearPending && backlog.awaitingKeyframeAfter && backlog.notifyNeedKeyframe,
            "backlog abandons GOP and requests a reliable anchor");

    const auto acceptedP = DecidePushAccessUnit(true, false, false, false);
    Require(acceptedP.result == PushAccessUnitResult::Accepted && acceptedP.enqueue,
            "healthy P-frame enters ordered pending queue");
    Require(!acceptedP.clearPending && !acceptedP.awaitingKeyframeAfter,
            "healthy P-frame preserves active GOP");
    return 0;
}
