#pragma once

#include "superconnect_input_ownership.h"

#include <array>
#include <cstddef>
#include <cstdint>

#if defined(__GNUC__) || defined(__clang__)
#define SC_ANDROID_INPUT_EXPORT __attribute__((visibility("default")))
#else
#define SC_ANDROID_INPUT_EXPORT
#endif

extern "C" SC_ANDROID_INPUT_EXPORT std::uint32_t
sc_android_input_ownership_active_marker_v1(void);

namespace superconnect::android_input_ownership {

struct Handle {
    ScInputOwnershipV1* ownership = nullptr;
};

struct Event {
    std::uint32_t type = 0;
    std::uint32_t value = 0;
    std::uint64_t generation = 0;
    std::uint64_t sequence = 0;
    std::uint64_t driver_operation_id = 0;
    std::uint64_t remote_reset_id = 0;
};

struct Effects {
    std::array<ScInputOwnershipEffectV1, SC_INPUT_OWNERSHIP_MAX_EFFECTS> values{};
    std::size_t written = 0;
};

ScStatus New(std::uint64_t first_action_id, Handle** output);
ScStatus Apply(Handle* handle, const Event& event, Effects* output);
ScStatus Snapshot(const Handle* handle, ScInputOwnershipSnapshotV1* output);
ScStatus Free(Handle* handle);

}  // namespace superconnect::android_input_ownership

#undef SC_ANDROID_INPUT_EXPORT
