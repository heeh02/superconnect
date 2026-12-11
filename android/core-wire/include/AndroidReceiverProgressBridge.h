#pragma once

#include "superconnect_receiver_progress.h"

#include <cstdint>

#if defined(__GNUC__) || defined(__clang__)
#define SC_ANDROID_PROGRESS_EXPORT __attribute__((visibility("default")))
#else
#define SC_ANDROID_PROGRESS_EXPORT
#endif

extern "C" SC_ANDROID_PROGRESS_EXPORT std::uint32_t
sc_android_receiver_progress_active_marker_v1(void);

namespace superconnect::android_receiver_progress {

struct Handle {
    ScReceiverProgressV1* progress = nullptr;
};

struct Event {
    std::uint32_t type = 0;
    bool anchor = false;
    std::uint32_t fatal_reason = 0;
    std::uint64_t session_generation = 0;
    std::uint64_t source_frame_id = 0;
    std::uint64_t observed_at_us = 0;
};

ScStatus New(std::uint32_t max_tracked_frames, std::uint64_t session_generation,
             std::uint64_t started_at_us, Handle** output);
ScStatus Apply(Handle* handle, const Event& input, ScReceiverProgressEffectV1* output);
ScStatus Snapshot(Handle* handle, std::uint64_t observed_at_us,
                  ScReceiverProgressSnapshotV1* output);
ScStatus Free(Handle* handle);

}  // namespace superconnect::android_receiver_progress

#undef SC_ANDROID_PROGRESS_EXPORT
