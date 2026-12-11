#ifndef SUPERCONNECT_VIDEO_SUBMISSION_ADMISSION_H
#define SUPERCONNECT_VIDEO_SUBMISSION_ADMISSION_H

#include <cstdint>

namespace superconnect {

// Decoder queue budgets are deliberately explicit and host-testable.  Low-latency mode still needs
// a small callback/jitter bubble: a single pending AU made an ordinary 10–20 ms hardware callback
// hiccup abandon the entire GOP and request another IDR, which is perceived as UDP stutter.  The
// budget remains bounded by both count and age, so sustained overload cannot turn into an unbounded
// latency queue.  Reliable TCP keeps its wider compatibility bubble.
struct DecoderPendingBudget {
    std::uint32_t maxPending;
    std::int64_t maxAgeUs;
    std::uint32_t maxDecodeInFlight;
};

constexpr DecoderPendingBudget PendingBudgetForMode(bool lowLatency) {
    return lowLatency
        ? DecoderPendingBudget{3u, 50'000, 3u}
        : DecoderPendingBudget{8u, 75'000, 4u};
}

// Stable native→NAPI result codes. Accepted means the access unit entered the decoder's ordered
// pending queue (or was synchronously handed to the codec). It does NOT promise decoded output.
// Later codec/input failures re-arm the gate and travel through the existing need-keyframe callback;
// because every later P-frame uses the same queue, none can overtake an Accepted anchor there.
enum class PushAccessUnitResult : std::int32_t {
    Accepted = 0,
    DroppedAwaitingKeyframe = 1,
    DecoderNotReady = 2,
    InputFailure = 3,
    Backlog = 4,
};

struct PushAccessUnitAdmission {
    PushAccessUnitResult result;
    bool enqueue;
    bool clearPending;
    bool awaitingKeyframeAfter;
    bool notifyNeedKeyframe;
};

// Pure, host-testable admission decision. Platform codec calls remain in VideoDecoder::feed().
constexpr PushAccessUnitAdmission DecidePushAccessUnit(
    bool decoderReady,
    bool awaitingKeyframe,
    bool isKeyframe,
    bool backlogExceeded
) {
    if (!decoderReady) {
        return {PushAccessUnitResult::DecoderNotReady, false, false, awaitingKeyframe, false};
    }
    if (isKeyframe) {
        return {PushAccessUnitResult::Accepted, true, true, false, false};
    }
    if (awaitingKeyframe) {
        return {PushAccessUnitResult::DroppedAwaitingKeyframe, false, false, true, false};
    }
    if (backlogExceeded) {
        return {PushAccessUnitResult::Backlog, false, true, true, true};
    }
    return {PushAccessUnitResult::Accepted, true, false, false, false};
}

}  // namespace superconnect

#endif  // SUPERCONNECT_VIDEO_SUBMISSION_ADMISSION_H
