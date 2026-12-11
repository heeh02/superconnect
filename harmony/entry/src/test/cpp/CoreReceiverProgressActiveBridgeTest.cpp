#include "CoreReceiverProgressActiveBridge.h"

#include <cassert>
#include <cstdio>
#include <cstdint>
#include <vector>

namespace {

struct StageFact {
    std::uint32_t type;
    std::uint64_t generation;
    std::uint64_t frame;
};

struct StageRecord {
    superconnect::receiver_progress::ReceiverProgressOwner* owner = nullptr;
    std::vector<StageFact> facts;
};

void CaptureStage(std::uint32_t type, std::uint64_t generation,
                  std::uint64_t frame, void* context) {
    auto* record = static_cast<StageRecord*>(context);
    assert(record != nullptr && record->owner != nullptr);
    // This callback must run after the owner mutex is released; re-entering Generation proves it.
    assert(record->owner->Generation() == generation);
    record->facts.push_back({type, generation, frame});
}

ScReceiverProgressEventV1 Event(std::uint32_t type, std::uint64_t generation,
                                std::uint64_t frame, std::uint64_t at,
                                bool anchor = false, std::uint32_t fatal = 0) {
    ScReceiverProgressEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = type;
    event.anchor = anchor ? 1u : 0u;
    event.fatal_reason = fatal;
    event.session_generation = generation;
    event.source_frame_id = frame;
    event.observed_at_us = at;
    return event;
}

ScReceiverProgressEffectV1 Apply(superconnect::receiver_progress::ReceiverProgressOwner& owner,
                                 const ScReceiverProgressEventV1& event) {
    ScReceiverProgressEffectV1 effect{};
    effect.struct_size = sizeof(effect);
    effect.api_version = SC_API_VERSION_V1;
    const ScStatus status = owner.Apply(event, &effect);
    if (status != SC_OK) std::fprintf(stderr, "progress apply status=%d type=%u gen=%llu frame=%llu at=%llu\n",
        status, event.type, static_cast<unsigned long long>(event.session_generation),
        static_cast<unsigned long long>(event.source_frame_id),
        static_cast<unsigned long long>(event.observed_at_us));
    assert(status == SC_OK);
    return effect;
}

ScReceiverProgressSnapshotV1 Snapshot(
    const superconnect::receiver_progress::ReceiverProgressOwner& owner, std::uint64_t now) {
    ScReceiverProgressSnapshotV1 snapshot{};
    snapshot.struct_size = sizeof(snapshot);
    snapshot.api_version = SC_API_VERSION_V1;
    assert(owner.Snapshot(now, &snapshot) == SC_OK);
    return snapshot;
}

}  // namespace

int main() {
    using superconnect::receiver_progress::ReceiverProgressOwner;
    ReceiverProgressOwner owner;
    assert(owner.Available());
    ScReceiverProgressConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.max_tracked_frames = 8;
    config.session_generation = 10;
    config.started_at_us = 100;
    assert(owner.Begin(config) == SC_OK);

    // sourceFrameId=0 is a black hole: it is diagnosed but never counted or tracked.
    auto invalid = Event(SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE, 10, 0, 101, true);
    ScReceiverProgressEffectV1 rejected{};
    rejected.struct_size = sizeof(rejected);
    rejected.api_version = SC_API_VERSION_V1;
    assert(owner.Apply(invalid, &rejected) == SC_INVALID_ARGUMENT);
    auto snapshot = Snapshot(owner, 102);
    assert(snapshot.stage_counts[0] == 0);
    assert(snapshot.phase == SC_RECEIVER_PROGRESS_PHASE_AWAITING_ANCHOR);

    auto effect = Apply(owner, Event(SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE, 10, 7, 110, true));
    assert(effect.type == SC_RECEIVER_PROGRESS_EFFECT_STAGE_RECORDED);
    assert(owner.RecordDecoderStage(SC_RECEIVER_PROGRESS_EVENT_DECODER_SUBMIT, 10, 7, 120) == SC_OK);
    assert(owner.RecordDecoderStage(SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT, 10, 7, 130) == SC_OK);
    snapshot = Snapshot(owner, 131);
    assert(snapshot.phase == SC_RECEIVER_PROGRESS_PHASE_ACTIVE);
    assert(snapshot.stage_counts[2] == 1);

    assert(owner.RecordDecoderStage(SC_RECEIVER_PROGRESS_EVENT_RENDER_CALLED, 10, 7, 140) == SC_OK);
    snapshot = Snapshot(owner, 150);
    assert(snapshot.bottleneck_stage == SC_RECEIVER_PROGRESS_BOTTLENECK_PRESENTED);
    assert(snapshot.stage_counts[3] == 1);
    assert(snapshot.stage_counts[4] == 0);  // render call is not panel presentation proof.
    assert(owner.RecordDecoderStage(SC_RECEIVER_PROGRESS_EVENT_PRESENTED, 10, 7, 141)
        == SC_INVALID_ARGUMENT);
    assert(owner.EndObservation(10, 7, 142) == SC_OK);
    snapshot = Snapshot(owner, 143);
    assert(snapshot.tracked_frames == 0);
    assert(snapshot.in_flight_frames == 0);
    assert(snapshot.stage_counts[4] == 0);

    // XComponent surface loss is recovery within the same authenticated generation. It flushes the
    // old frame lineage, and only a fresh anchor DecoderOutput may reactivate the receiver.
    assert(owner.RecordLifecycle(SC_RECEIVER_PROGRESS_EVENT_RECOVERY_STARTED, 145) == SC_OK);
    snapshot = Snapshot(owner, 146);
    assert(snapshot.phase == SC_RECEIVER_PROGRESS_PHASE_RECOVERING);
    assert(owner.RecordLifecycle(SC_RECEIVER_PROGRESS_EVENT_PRESENTED, 147)
        == SC_INVALID_ARGUMENT);
    Apply(owner, Event(SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE, 10, 8, 148, true));
    StageRecord stages{&owner, {}};
    owner.SetStageCallback(CaptureStage, &stages);
    assert(owner.WatchFrame(8) == SC_OK);
    assert(owner.RecordDecoderStage(SC_RECEIVER_PROGRESS_EVENT_DECODER_SUBMIT, 9, 8, 148)
        == SC_OK);
    assert(stages.facts.empty());
    assert(owner.RecordDecoderStage(SC_RECEIVER_PROGRESS_EVENT_DECODER_SUBMIT, 10, 8, 149) == SC_OK);
    assert(stages.facts.size() == 1);
    assert(stages.facts[0].type == SC_RECEIVER_PROGRESS_EVENT_DECODER_SUBMIT);
    assert(stages.facts[0].generation == 10 && stages.facts[0].frame == 8);
    snapshot = Snapshot(owner, 150);
    assert(snapshot.phase == SC_RECEIVER_PROGRESS_PHASE_RECOVERING);
    assert(owner.RecordDecoderStage(SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT, 10, 8, 151) == SC_OK);
    assert(stages.facts.size() == 2);
    assert(stages.facts[1].type == SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT);
    assert(stages.facts[1].generation == 10 && stages.facts[1].frame == 8);
    assert(owner.RecordDecoderStage(SC_RECEIVER_PROGRESS_EVENT_RENDER_CALLED, 10, 8, 152) == SC_OK);
    assert(stages.facts.size() == 2);
    snapshot = Snapshot(owner, 152);
    assert(snapshot.phase == SC_RECEIVER_PROGRESS_PHASE_ACTIVE);

    effect = Apply(owner, Event(SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT, 9, 7, 153));
    assert(effect.type == SC_RECEIVER_PROGRESS_EFFECT_IGNORED);
    assert(effect.ignore_reason == SC_RECEIVER_PROGRESS_IGNORE_STALE_GENERATION);

    assert(owner.RecordFatal(SC_RECEIVER_PROGRESS_FATAL_DECODER, 10, 160) == SC_OK);
    snapshot = Snapshot(owner, 161);
    assert(snapshot.phase == SC_RECEIVER_PROGRESS_PHASE_FATAL);
    assert(snapshot.fatal_reason == SC_RECEIVER_PROGRESS_FATAL_DECODER);

    config.session_generation = 11;
    config.started_at_us = 170;
    assert(owner.Begin(config) == SC_OK);
    snapshot = Snapshot(owner, 171);
    assert(snapshot.phase == SC_RECEIVER_PROGRESS_PHASE_AWAITING_ANCHOR);
    assert(snapshot.session_generation == 11);
    assert(snapshot.latest_source_frame_ids[0] == 0);
    assert(snapshot.reset_count == 1);

    // A late callback from the fatal codec cannot contaminate the replacement generation.
    const std::uint64_t staleBefore =
        snapshot.ignored_counts[SC_RECEIVER_PROGRESS_IGNORE_STALE_GENERATION - 1];
    assert(owner.RecordDecoderStage(SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT, 10, 7, 172)
        == SC_OK);
    snapshot = Snapshot(owner, 173);
    assert(snapshot.ignored_counts[SC_RECEIVER_PROGRESS_IGNORE_STALE_GENERATION - 1]
        == staleBefore + 1);
    assert(snapshot.stage_counts[4] == 0);
    assert(owner.RecordFatal(SC_RECEIVER_PROGRESS_FATAL_DECODER, 10, 174) == SC_OK);
    snapshot = Snapshot(owner, 175);
    assert(snapshot.phase == SC_RECEIVER_PROGRESS_PHASE_AWAITING_ANCHOR);
    assert(snapshot.ignored_counts[SC_RECEIVER_PROGRESS_IGNORE_STALE_GENERATION - 1]
        == staleBefore + 2);

    owner.SetStageCallback(nullptr, nullptr);
    assert(owner.Close() == SC_OK);
    assert(owner.Close() == SC_OK);

    // A platform without a trustworthy Presented producer must remain observable beyond the
    // bounded tracker capacity without inventing presentation facts.
    ReceiverProgressOwner longRun;
    config.max_tracked_frames = 8;
    config.session_generation = 20;
    config.started_at_us = 1'000;
    assert(longRun.Begin(config) == SC_OK);
    constexpr std::uint64_t kLongRunFrames = 128;
    for (std::uint64_t frame = 1; frame <= kLongRunFrames; ++frame) {
        const std::uint64_t at = 1'000 + frame * 10;
        effect = Apply(longRun, Event(SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE,
            20, frame, at, frame == 1));
        assert(effect.type == SC_RECEIVER_PROGRESS_EFFECT_STAGE_RECORDED);
        assert(longRun.RecordDecoderStage(
            SC_RECEIVER_PROGRESS_EVENT_DECODER_SUBMIT, 20, frame, at + 1) == SC_OK);
        assert(longRun.RecordDecoderStage(
            SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT, 20, frame, at + 2) == SC_OK);
        assert(longRun.RecordDecoderStage(
            SC_RECEIVER_PROGRESS_EVENT_RENDER_CALLED, 20, frame, at + 3) == SC_OK);
        assert(longRun.EndObservation(20, frame, at + 4) == SC_OK);
        snapshot = Snapshot(longRun, at + 5);
        assert(snapshot.stage_counts[0] == frame);
        assert(snapshot.stage_counts[1] == frame);
        assert(snapshot.stage_counts[2] == frame);
        assert(snapshot.stage_counts[3] == frame);
        assert(snapshot.stage_counts[4] == 0);
        assert(snapshot.tracked_frames == 0);
        assert(snapshot.in_flight_frames == 0);
    }
    snapshot = Snapshot(longRun, 3'000);
    assert(snapshot.stage_counts[0] == kLongRunFrames);
    assert(snapshot.stage_counts[1] == kLongRunFrames);
    assert(snapshot.stage_counts[2] == kLongRunFrames);
    assert(snapshot.stage_counts[3] == kLongRunFrames);
    assert(snapshot.stage_counts[4] == 0);
    assert(snapshot.tracked_frames == 0);
    assert(snapshot.in_flight_frames == 0);
    assert(longRun.Close() == SC_OK);
    return 0;
}
