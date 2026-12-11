#pragma once

#include "superconnect_connection_recovery.h"

#include <array>
#include <cstddef>
#include <cstdint>

#if defined(__GNUC__) || defined(__clang__)
#define SC_ANDROID_CONNECTION_RECOVERY_EXPORT __attribute__((visibility("default")))
#else
#define SC_ANDROID_CONNECTION_RECOVERY_EXPORT
#endif

extern "C" SC_ANDROID_CONNECTION_RECOVERY_EXPORT std::uint32_t
sc_android_standard_connection_recovery_active_marker_v1(void);

namespace superconnect::android_standard_recovery {

struct Handle { ScConnectionRecoveryV1* recovery = nullptr; };
struct Event {
    std::uint32_t type = 0;
    std::uint32_t value = 0;
    std::uint64_t generation = 0;
    std::uint64_t endpoint_id = 0;
    std::uint64_t attempt_id = 0;
    std::uint64_t timer_token = 0;
    std::uint64_t session_generation = 0;
};
struct Effects {
    std::array<ScConnectionRecoveryEffectV1, SC_CONNECTION_MAX_EFFECTS> values{};
    std::size_t written = 0;
};

std::uint32_t Marker();
ScStatus New(std::uint64_t first_request_id, Handle** output);
ScStatus Apply(Handle* handle, const Event& input, Effects* output);
ScStatus Snapshot(const Handle* handle, ScConnectionRecoverySnapshotV1* output);
ScStatus Free(Handle* handle);

}  // namespace superconnect::android_standard_recovery

#undef SC_ANDROID_CONNECTION_RECOVERY_EXPORT
