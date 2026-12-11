#pragma once

#include "superconnect_media_recovery.h"

#include <array>
#include <cstddef>
#include <cstdint>
#include <vector>

#if defined(__GNUC__) || defined(__clang__)
#define SC_ANDROID_MEDIA_RECOVERY_EXPORT __attribute__((visibility("default")))
#else
#define SC_ANDROID_MEDIA_RECOVERY_EXPORT
#endif

extern "C" SC_ANDROID_MEDIA_RECOVERY_EXPORT std::uint32_t
sc_android_standard_source_media_recovery_active_marker_v1(void);

namespace superconnect::android_standard_media_recovery {

struct Handle {
    ScMediaRecoveryV1* recovery = nullptr;
};

struct Event {
    std::uint32_t type = 0;
    std::uint64_t generation = 0;
    std::uint64_t recovery_id = 0;
    std::uint64_t timer_id = 0;
    std::uint64_t source_frame_id = 0;
};

struct Effects {
    std::array<ScMediaRecoveryEffectV1, SC_MEDIA_RECOVERY_MAX_EFFECTS> values{};
    std::size_t written = 0;
};

std::uint32_t Marker();
ScStatus New(std::uint64_t generation, std::uint32_t max_attempts,
             std::uint64_t first_recovery_id, std::uint64_t first_timer_id,
             Handle** output);
ScStatus Apply(Handle* handle, const Event& input, Effects* output);
ScStatus Snapshot(const Handle* handle, ScMediaRecoverySnapshotV1* output);
ScStatus Free(Handle* handle);
ScStatus EncodeWire(std::uint32_t message_type, std::uint64_t generation,
                    std::uint64_t recovery_id, std::uint64_t source_frame_id,
                    std::vector<std::uint8_t>* output);
ScStatus DecodeWire(const std::uint8_t* input, std::size_t length,
                    ScMediaRecoveryWireV1* output);

}  // namespace superconnect::android_standard_media_recovery

#undef SC_ANDROID_MEDIA_RECOVERY_EXPORT
