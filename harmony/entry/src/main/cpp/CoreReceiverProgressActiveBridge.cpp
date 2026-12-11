#include "CoreReceiverProgressActiveBridge.h"

#include <chrono>
#include "superconnect_core.h"

namespace superconnect::receiver_progress {
namespace {

ScReceiverProgressEffectV1 EmptyEffect() {
    ScReceiverProgressEffectV1 effect{};
    effect.struct_size = sizeof(effect);
    effect.api_version = SC_API_VERSION_V1;
    return effect;
}

}  // namespace

std::uint64_t MonotonicNowUs() {
    const auto count = std::chrono::duration_cast<std::chrono::microseconds>(
        std::chrono::steady_clock::now().time_since_epoch()).count();
    return count > 0 ? static_cast<std::uint64_t>(count) : 1u;
}

ReceiverProgressOwner::~ReceiverProgressOwner() { static_cast<void>(Close()); }

bool ReceiverProgressOwner::Available() const {
    return sc_core_abi_version_v1() == SC_API_VERSION_V1;
}

ScStatus ReceiverProgressOwner::Begin(const ScReceiverProgressConfigV1& config) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (!Available()) return SC_UNSUPPORTED_VERSION;
    if (config.struct_size != sizeof(config) || config.api_version != SC_API_VERSION_V1
        || config.reserved != 0 || config.max_tracked_frames == 0
        || config.max_tracked_frames > SC_RECEIVER_PROGRESS_MAX_TRACKED_FRAMES
        || config.session_generation == 0 || config.started_at_us == 0) {
        return SC_INVALID_ARGUMENT;
    }
    if (handle_ == nullptr) {
        ScReceiverProgressV1* next = nullptr;
        const ScStatus status = sc_receiver_progress_new_v1(&config, &next);
        if (status == SC_OK) {
            handle_ = next;
            generation_ = config.session_generation;
            maxTrackedFrames_ = config.max_tracked_frames;
            watchedFrameId_ = 0;
        }
        return status;
    }
    if (config.max_tracked_frames != maxTrackedFrames_
        || config.session_generation < generation_) return SC_INVALID_ARGUMENT;
    if (config.session_generation == generation_) return SC_OK;
    ScReceiverProgressEventV1 reset{};
    reset.struct_size = sizeof(reset);
    reset.api_version = SC_API_VERSION_V1;
    reset.type = SC_RECEIVER_PROGRESS_EVENT_RESET;
    reset.session_generation = config.session_generation;
    reset.observed_at_us = config.started_at_us;
    ScReceiverProgressEffectV1 effect = EmptyEffect();
    const ScStatus status = ApplyLocked(reset, &effect);
    if (status == SC_OK && effect.type != SC_RECEIVER_PROGRESS_EFFECT_IGNORED) {
        generation_ = config.session_generation;
        watchedFrameId_ = 0;
    }
    return status;
}

ScStatus ReceiverProgressOwner::Apply(const ScReceiverProgressEventV1& event,
                                      ScReceiverProgressEffectV1* output) {
    std::lock_guard<std::mutex> lock(mutex_);
    return ApplyLocked(event, output);
}

ScStatus ReceiverProgressOwner::ApplyLocked(const ScReceiverProgressEventV1& event,
                                            ScReceiverProgressEffectV1* output) {
    if (handle_ == nullptr || output == nullptr) return SC_INVALID_ARGUMENT;
    return sc_receiver_progress_apply_v1(handle_, &event, output);
}

ScStatus ReceiverProgressOwner::Snapshot(std::uint64_t observedAtUs,
                                         ScReceiverProgressSnapshotV1* output) const {
    std::lock_guard<std::mutex> lock(mutex_);
    if (handle_ == nullptr || output == nullptr) return SC_INVALID_ARGUMENT;
    return sc_receiver_progress_snapshot_v1(handle_, observedAtUs, output);
}

ScStatus ReceiverProgressOwner::RecordDecoderStage(std::uint32_t eventType,
                                                   std::uint64_t sessionGeneration,
                                                   std::uint64_t sourceFrameId,
                                                   std::uint64_t observedAtUs) {
    if (sessionGeneration == 0 || sourceFrameId == 0
        || (eventType != SC_RECEIVER_PROGRESS_EVENT_DECODER_SUBMIT
            && eventType != SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT
            && eventType != SC_RECEIVER_PROGRESS_EVENT_RENDER_CALLED)) {
        return SC_INVALID_ARGUMENT;
    }
    ReceiverStageCallback callback = nullptr;
    void* context = nullptr;
    ScStatus status = SC_INVALID_ARGUMENT;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (handle_ == nullptr || generation_ == 0) return SC_INVALID_ARGUMENT;
        ScReceiverProgressEventV1 event{};
        event.struct_size = sizeof(event);
        event.api_version = SC_API_VERSION_V1;
        event.type = eventType;
        // Use the generation captured by the codec/AU, not generation_. A late callback after Reset
        // reaches Rust as stale instead of being relabelled into the replacement session.
        event.session_generation = sessionGeneration;
        event.source_frame_id = sourceFrameId;
        event.observed_at_us = observedAtUs == 0 ? MonotonicNowUs() : observedAtUs;
        ScReceiverProgressEffectV1 effect = EmptyEffect();
        status = ApplyLocked(event, &effect);
        if (status == SC_OK && effect.type != SC_RECEIVER_PROGRESS_EFFECT_IGNORED
            && sourceFrameId == watchedFrameId_
            && (eventType == SC_RECEIVER_PROGRESS_EVENT_DECODER_SUBMIT
                || eventType == SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT)) {
            callback = stageCallback_;
            context = stageCallbackContext_;
            if (eventType == SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT) watchedFrameId_ = 0;
        }
    }
    if (callback != nullptr) callback(eventType, sessionGeneration, sourceFrameId, context);
    return status;
}

ScStatus ReceiverProgressOwner::EndObservation(std::uint64_t sessionGeneration,
                                               std::uint64_t sourceFrameId,
                                               std::uint64_t observedAtUs) {
    if (sessionGeneration == 0 || sourceFrameId == 0) return SC_INVALID_ARGUMENT;
    std::lock_guard<std::mutex> lock(mutex_);
    if (handle_ == nullptr || generation_ == 0) return SC_INVALID_ARGUMENT;
    ScReceiverProgressEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = SC_RECEIVER_PROGRESS_EVENT_OBSERVATION_ENDED;
    // Harmony currently has no trustworthy scan-out callback. Preserve the generation captured
    // with the AU so a late render completion is rejected as stale by Rust.
    event.session_generation = sessionGeneration;
    event.source_frame_id = sourceFrameId;
    event.observed_at_us = observedAtUs == 0 ? MonotonicNowUs() : observedAtUs;
    ScReceiverProgressEffectV1 effect = EmptyEffect();
    return ApplyLocked(event, &effect);
}

ScStatus ReceiverProgressOwner::RecordLifecycle(std::uint32_t eventType,
                                                std::uint64_t observedAtUs) {
    if (eventType != SC_RECEIVER_PROGRESS_EVENT_AWAITING_ANCHOR
        && eventType != SC_RECEIVER_PROGRESS_EVENT_RECOVERY_STARTED) {
        return SC_INVALID_ARGUMENT;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    if (handle_ == nullptr || generation_ == 0) return SC_INVALID_ARGUMENT;
    ScReceiverProgressEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = eventType;
    event.session_generation = generation_;
    event.observed_at_us = observedAtUs == 0 ? MonotonicNowUs() : observedAtUs;
    ScReceiverProgressEffectV1 effect = EmptyEffect();
    return ApplyLocked(event, &effect);
}

ScStatus ReceiverProgressOwner::RecordFatal(std::uint32_t fatalReason,
                                            std::uint64_t sessionGeneration,
                                            std::uint64_t observedAtUs) {
    if (sessionGeneration == 0) return SC_INVALID_ARGUMENT;
    std::lock_guard<std::mutex> lock(mutex_);
    if (handle_ == nullptr || generation_ == 0) return SC_INVALID_ARGUMENT;
    ScReceiverProgressEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = SC_RECEIVER_PROGRESS_EVENT_FATAL;
    event.fatal_reason = fatalReason;
    event.session_generation = sessionGeneration;
    event.observed_at_us = observedAtUs == 0 ? MonotonicNowUs() : observedAtUs;
    ScReceiverProgressEffectV1 effect = EmptyEffect();
    return ApplyLocked(event, &effect);
}

ScStatus ReceiverProgressOwner::Close() {
    std::lock_guard<std::mutex> lock(mutex_);
    ScReceiverProgressV1* old = handle_;
    handle_ = nullptr;
    generation_ = 0;
    maxTrackedFrames_ = 0;
    watchedFrameId_ = 0;
    return old == nullptr ? SC_OK : sc_receiver_progress_free_v1(old);
}

ScStatus ReceiverProgressOwner::WatchFrame(std::uint64_t sourceFrameId) {
    if (sourceFrameId == 0) return SC_INVALID_ARGUMENT;
    std::lock_guard<std::mutex> lock(mutex_);
    if (handle_ == nullptr || generation_ == 0) return SC_INVALID_ARGUMENT;
    watchedFrameId_ = sourceFrameId;
    return SC_OK;
}

void ReceiverProgressOwner::SetStageCallback(ReceiverStageCallback callback, void* context) {
    std::lock_guard<std::mutex> lock(mutex_);
    stageCallback_ = callback;
    stageCallbackContext_ = callback == nullptr ? nullptr : context;
}

std::uint64_t ReceiverProgressOwner::Generation() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return generation_;
}

ReceiverProgressOwner& SharedReceiverProgressOwner() {
    static ReceiverProgressOwner owner;
    return owner;
}

}  // namespace superconnect::receiver_progress

extern "C" std::uint32_t sc_harmony_receiver_progress_active_marker_v1(void) {
    return sc_core_abi_version_v1();
}
