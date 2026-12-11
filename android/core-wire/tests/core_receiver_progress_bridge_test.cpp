#include "AndroidReceiverProgressBridge.h"

#include <array>
#include <cstdint>

namespace progress = superconnect::android_receiver_progress;

namespace {

progress::Event Stage(std::uint32_t type, std::uint64_t generation,
                      std::uint64_t frame_id, std::uint64_t time_us,
                      bool anchor = false) {
    return {type, anchor, 0, generation, frame_id, time_us};
}

bool ApplyOk(progress::Handle* handle, const progress::Event& event,
             ScReceiverProgressEffectV1* effect) {
    return progress::Apply(handle, event, effect) == SC_OK;
}

bool StageCountsEqual(const ScReceiverProgressSnapshotV1& snapshot,
                      const std::array<std::uint64_t, 5>& expected) {
    for (std::size_t index = 0; index < expected.size(); ++index) {
        if (snapshot.stage_counts[index] != expected[index]) return false;
    }
    return true;
}

}  // namespace

int main() {
    progress::Handle* handle = nullptr;
    if (progress::New(8, 1, 100, &handle) != SC_OK || handle == nullptr) return 1;

    ScReceiverProgressSnapshotV1 snapshot{};
    if (progress::Snapshot(handle, 110, &snapshot) != SC_OK ||
        snapshot.phase != SC_RECEIVER_PROGRESS_PHASE_AWAITING_ANCHOR ||
        !StageCountsEqual(snapshot, {})) {
        return 2;
    }

    ScReceiverProgressEffectV1 effect{};
    if (!ApplyOk(handle, Stage(SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE, 1, 40, 120, true),
                 &effect) ||
        !ApplyOk(handle, Stage(SC_RECEIVER_PROGRESS_EVENT_DECODER_SUBMIT, 1, 40, 130), &effect) ||
        !ApplyOk(handle, Stage(SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT, 1, 40, 140), &effect)) {
        return 3;
    }
    if ((effect.flags & SC_RECEIVER_PROGRESS_EFFECT_FLAG_ANCHOR_ACTIVATED) == 0 ||
        progress::Snapshot(handle, 141, &snapshot) != SC_OK ||
        snapshot.phase != SC_RECEIVER_PROGRESS_PHASE_ACTIVE) {
        return 4;
    }
    if (!ApplyOk(handle, Stage(SC_RECEIVER_PROGRESS_EVENT_RENDER_CALLED, 1, 40, 145), &effect) ||
        progress::Snapshot(handle, 150, &snapshot) != SC_OK || snapshot.stage_counts[3] != 1 ||
        snapshot.stage_counts[4] != 0 ||
        snapshot.bottleneck_stage != SC_RECEIVER_PROGRESS_BOTTLENECK_PRESENTED) {
        return 5;
    }

    if (!ApplyOk(handle, {SC_RECEIVER_PROGRESS_EVENT_FATAL, false,
                          SC_RECEIVER_PROGRESS_FATAL_DECODER, 1, 0, 160}, &effect) ||
        effect.type != SC_RECEIVER_PROGRESS_EFFECT_FATAL_LATCHED) {
        return 6;
    }
    if (!ApplyOk(handle, {SC_RECEIVER_PROGRESS_EVENT_RESET, false, 0, 2, 0, 170}, &effect) ||
        effect.phase != SC_RECEIVER_PROGRESS_PHASE_AWAITING_ANCHOR) {
        return 7;
    }
    if (!ApplyOk(handle, Stage(SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT, 1, 40, 180), &effect) ||
        effect.ignore_reason != SC_RECEIVER_PROGRESS_IGNORE_STALE_GENERATION) {
        return 8;
    }

    if (!ApplyOk(handle, Stage(SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE, 2, 41, 190, true),
                 &effect) ||
        !ApplyOk(handle, Stage(SC_RECEIVER_PROGRESS_EVENT_DECODER_SUBMIT, 2, 41, 200), &effect) ||
        !ApplyOk(handle, Stage(SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT, 2, 41, 210), &effect) ||
        !ApplyOk(handle, Stage(SC_RECEIVER_PROGRESS_EVENT_RENDER_CALLED, 2, 41, 220), &effect) ||
        !ApplyOk(handle, Stage(SC_RECEIVER_PROGRESS_EVENT_PRESENTED, 2, 41, 230), &effect)) {
        return 9;
    }
    if (progress::Snapshot(handle, 240, &snapshot) != SC_OK ||
        !StageCountsEqual(snapshot, {2, 2, 2, 2, 1}) ||
        snapshot.reset_count != 1 || snapshot.fatal_count != 1 ||
        snapshot.in_flight_frames != 0) {
        return 10;
    }
    return progress::Free(handle) == SC_OK ? 0 : 11;
}
