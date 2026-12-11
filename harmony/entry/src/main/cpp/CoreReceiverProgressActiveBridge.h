#pragma once

#include <cstdint>
#include <mutex>

#include "superconnect_receiver_progress.h"

#if defined(_WIN32)
#define SC_HARMONY_RECEIVER_PROGRESS_EXPORT __declspec(dllexport)
#else
#define SC_HARMONY_RECEIVER_PROGRESS_EXPORT __attribute__((visibility("default")))
#endif

extern "C" SC_HARMONY_RECEIVER_PROGRESS_EXPORT std::uint32_t
sc_harmony_receiver_progress_active_marker_v1(void);

namespace superconnect::receiver_progress {

using ReceiverStageCallback = void (*)(std::uint32_t eventType,
                                       std::uint64_t sessionGeneration,
                                       std::uint64_t sourceFrameId,
                                       void* context);

std::uint64_t MonotonicNowUs();

/**
 * Process-wide, serial owner for the active receiver lineage.
 *
 * ArkTS supplies only versioned lifecycle/receiver-complete records. Native decoder callbacks call
 * RecordDecoderStage at the exact OH_AVCodec boundary. The mutex is the sole serialization point for
 * the Rust handle; no caller pointer, codec, surface or UI object crosses the core ABI.
 */
class ReceiverProgressOwner final {
public:
    ReceiverProgressOwner() = default;
    ~ReceiverProgressOwner();
    ReceiverProgressOwner(const ReceiverProgressOwner&) = delete;
    ReceiverProgressOwner& operator=(const ReceiverProgressOwner&) = delete;

    bool Available() const;
    ScStatus Begin(const ScReceiverProgressConfigV1& config);
    ScStatus Apply(const ScReceiverProgressEventV1& event,
                   ScReceiverProgressEffectV1* output);
    ScStatus Snapshot(std::uint64_t observedAtUs,
                      ScReceiverProgressSnapshotV1* output) const;
    ScStatus RecordDecoderStage(std::uint32_t eventType,
                                std::uint64_t sessionGeneration,
                                std::uint64_t sourceFrameId,
                                std::uint64_t observedAtUs = 0);
    ScStatus EndObservation(std::uint64_t sessionGeneration,
                            std::uint64_t sourceFrameId,
                            std::uint64_t observedAtUs = 0);
    ScStatus RecordLifecycle(std::uint32_t eventType,
                             std::uint64_t observedAtUs = 0);
    ScStatus RecordFatal(std::uint32_t fatalReason,
                         std::uint64_t sessionGeneration,
                         std::uint64_t observedAtUs = 0);
    ScStatus Close();
    std::uint64_t Generation() const;
    ScStatus WatchFrame(std::uint64_t sourceFrameId);
    void SetStageCallback(ReceiverStageCallback callback, void* context);

private:
    ScStatus ApplyLocked(const ScReceiverProgressEventV1& event,
                         ScReceiverProgressEffectV1* output);

    mutable std::mutex mutex_;
    ScReceiverProgressV1* handle_ = nullptr;
    std::uint64_t generation_ = 0;
    std::uint32_t maxTrackedFrames_ = 0;
    std::uint64_t watchedFrameId_ = 0;
    ReceiverStageCallback stageCallback_ = nullptr;
    void* stageCallbackContext_ = nullptr;
};

ReceiverProgressOwner& SharedReceiverProgressOwner();

}  // namespace superconnect::receiver_progress
