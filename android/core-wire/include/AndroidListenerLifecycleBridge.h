#pragma once

#include "superconnect_listener_lifecycle.h"

#include <array>
#include <cstddef>
#include <cstdint>

namespace superconnect::android_listener {

struct Handle {
    ScListenerLifecycleV1* lifecycle = nullptr;
};

struct Event {
    std::uint32_t type = 0;
    std::uint32_t route = 0;
    std::uint64_t endpoint_generation = 0;
    std::uint64_t attempt_id = 0;
    std::uint64_t timer_token = 0;
};

struct Effects {
    std::array<ScListenerLifecycleEffectV1, SC_LISTENER_MAX_EFFECTS> values{};
    std::size_t written = 0;
};

ScStatus New(const std::uint64_t* retry_delays_ms, std::size_t retry_delay_count,
             Handle** output);
ScStatus Apply(Handle* handle, const Event& event, Effects* output);
ScStatus Snapshot(Handle* handle, ScListenerLifecycleSnapshotV1* output);
ScStatus Free(Handle* handle);

}  // namespace superconnect::android_listener
