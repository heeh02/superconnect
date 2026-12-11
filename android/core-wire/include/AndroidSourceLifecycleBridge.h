#pragma once

#include "superconnect_source_lifecycle.h"

#include <array>
#include <cstddef>
#include <cstdint>

#if defined(__GNUC__) || defined(__clang__)
#define SC_ANDROID_SOURCE_LIFECYCLE_EXPORT __attribute__((visibility("default")))
#else
#define SC_ANDROID_SOURCE_LIFECYCLE_EXPORT
#endif

extern "C" SC_ANDROID_SOURCE_LIFECYCLE_EXPORT std::uint32_t
sc_android_standard_source_lifecycle_active_marker_v1(void);

namespace superconnect::android_source_lifecycle {

struct Handle {
    ScSourceLifecycleV1* lifecycle = nullptr;
};

struct Event {
    std::uint32_t type = 0;
    std::uint64_t generation = 0;
};

struct Effects {
    std::array<ScSourceLifecycleEffectV1, SC_SOURCE_LIFECYCLE_MAX_EFFECTS> values{};
    std::size_t written = 0;
    std::size_t required = 0;
};

ScStatus New(std::uint64_t first_generation, Handle** output);
ScStatus Apply(Handle* handle, const Event& event, Effects* output,
               std::size_t capacity = SC_SOURCE_LIFECYCLE_MAX_EFFECTS);
ScStatus AcceptsCallback(const Handle* handle, std::uint64_t generation, bool* output);
ScStatus Snapshot(const Handle* handle, ScSourceLifecycleSnapshotV1* output);
ScStatus Free(Handle* handle);

}  // namespace superconnect::android_source_lifecycle

#undef SC_ANDROID_SOURCE_LIFECYCLE_EXPORT
