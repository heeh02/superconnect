#pragma once

#include "superconnect_media_recovery.h"

#include <cstdint>

#if defined(__GNUC__) || defined(__clang__)
#define SC_ANDROID_MEDIA_RECEIVER_RECOVERY_EXPORT __attribute__((visibility("default")))
#else
#define SC_ANDROID_MEDIA_RECEIVER_RECOVERY_EXPORT
#endif

extern "C" SC_ANDROID_MEDIA_RECEIVER_RECOVERY_EXPORT std::uint32_t
sc_android_media_receiver_recovery_active_marker_v1(void);

namespace superconnect::android_media_receiver_recovery {

struct Handle {
    ScMediaReceiverV1* receiver = nullptr;
};

struct Event {
    std::uint32_t type = 0;
    std::uint32_t keyframe = 0;
    std::uint64_t decoder_generation = 0;
    std::uint64_t stream_epoch = 0;
    std::uint64_t recovery_id = 0;
    std::uint64_t source_frame_id = 0;
};

struct Result {
    std::uint32_t kind = 0;
    std::uint32_t reason = 0;
    std::uint64_t decoder_generation = 0;
    std::uint64_t stream_epoch = 0;
    std::uint64_t recovery_id = 0;
    std::uint64_t source_frame_id = 0;
};

std::uint32_t Marker();
ScStatus New(std::uint64_t decoder_generation, Handle** output);
ScStatus Apply(Handle* handle, const Event& input, Result* output);
ScStatus Free(Handle* handle);

}  // namespace superconnect::android_media_receiver_recovery

#undef SC_ANDROID_MEDIA_RECEIVER_RECOVERY_EXPORT
