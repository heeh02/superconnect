#include "AndroidSourceLifecycleBridge.h"

#include <cstdint>
#include <limits>

namespace lifecycle = superconnect::android_source_lifecycle;

namespace {

bool Apply(lifecycle::Handle* handle, std::uint32_t type, std::uint64_t generation,
           lifecycle::Effects* effects) {
    return lifecycle::Apply(handle, {type, generation}, effects) == SC_OK;
}

}  // namespace

int main() {
    if (sc_android_standard_source_lifecycle_active_marker_v1() != SC_API_VERSION_V1) return 1;
    lifecycle::Handle* handle = nullptr;
    if (lifecycle::New(7, nullptr) != SC_INVALID_ARGUMENT ||
        lifecycle::New(0, &handle) != SC_INVALID_ARGUMENT || handle != nullptr) return 2;
    if (lifecycle::New(7, &handle) != SC_OK || handle == nullptr) return 3;

    lifecycle::Effects effects{};
    bool accepted = false;
    if (lifecycle::Apply(handle, {SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED, 0}, &effects, 0) !=
            SC_BUFFER_TOO_SMALL || effects.required != 1 || effects.written != 0) {
        return 4;
    }
    ScSourceLifecycleSnapshotV1 snapshot{};
    if (lifecycle::Snapshot(handle, &snapshot) != SC_OK ||
        snapshot.phase != SC_SOURCE_LIFECYCLE_PHASE_IDLE || snapshot.last_generation != 6) {
        return 5;
    }
    if (lifecycle::Apply(nullptr, {SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED, 0}, &effects) !=
            SC_INVALID_ARGUMENT ||
        lifecycle::Snapshot(nullptr, &snapshot) != SC_INVALID_ARGUMENT ||
        lifecycle::AcceptsCallback(handle, 0, &accepted) != SC_INVALID_ARGUMENT) {
        return 5;
    }
    if (!Apply(handle, SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED, 0, &effects) ||
        effects.written != 1 || effects.values[0].type != SC_SOURCE_LIFECYCLE_EFFECT_START_DRIVERS ||
        effects.values[0].generation != 7) {
        return 6;
    }
    if (lifecycle::AcceptsCallback(handle, 7, &accepted) != SC_OK || !accepted ||
        lifecycle::AcceptsCallback(handle, 6, &accepted) != SC_OK || accepted) {
        return 7;
    }
    if (!Apply(handle, SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED, 0, &effects) ||
        effects.written != 1 || effects.values[0].type != SC_SOURCE_LIFECYCLE_EFFECT_REJECTED ||
        effects.values[0].rejection != SC_SOURCE_LIFECYCLE_REJECTION_ALREADY_RUNNING ||
        effects.values[0].generation != 7) {
        return 8;
    }
    if (!Apply(handle, SC_SOURCE_LIFECYCLE_EVENT_STOP_REQUESTED, 0, &effects) ||
        effects.written != 1 || effects.values[0].type != SC_SOURCE_LIFECYCLE_EFFECT_STOP_DRIVERS ||
        effects.values[0].generation != 7) {
        return 9;
    }
    if (lifecycle::AcceptsCallback(handle, 7, &accepted) != SC_OK || accepted) return 10;
    if (!Apply(handle, SC_SOURCE_LIFECYCLE_EVENT_STOP_REQUESTED, 0, &effects) ||
        effects.written != 0) {
        return 11;
    }
    if (!Apply(handle, SC_SOURCE_LIFECYCLE_EVENT_STOP_DRAINED, 6, &effects) ||
        effects.written != 0 || lifecycle::Snapshot(handle, &snapshot) != SC_OK ||
        snapshot.phase != SC_SOURCE_LIFECYCLE_PHASE_STOPPING) {
        return 12;
    }
    if (!Apply(handle, SC_SOURCE_LIFECYCLE_EVENT_STOP_DRAINED, 7, &effects) ||
        effects.written != 1 || effects.values[0].type != SC_SOURCE_LIFECYCLE_EFFECT_STOPPED ||
        effects.values[0].generation != 7) {
        return 13;
    }
    if (!Apply(handle, SC_SOURCE_LIFECYCLE_EVENT_STOP_DRAINED, 7, &effects) ||
        effects.written != 0 ||
        !Apply(handle, SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED, 0, &effects) ||
        effects.values[0].type != SC_SOURCE_LIFECYCLE_EFFECT_START_DRIVERS ||
        effects.values[0].generation != 8) {
        return 14;
    }
    if (lifecycle::Free(handle) != SC_OK) return 15;

    handle = nullptr;
    constexpr auto maximum = std::numeric_limits<std::uint64_t>::max();
    if (lifecycle::New(maximum, &handle) != SC_OK ||
        !Apply(handle, SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED, 0, &effects) ||
        effects.values[0].generation != maximum ||
        !Apply(handle, SC_SOURCE_LIFECYCLE_EVENT_STOP_REQUESTED, 0, &effects) ||
        !Apply(handle, SC_SOURCE_LIFECYCLE_EVENT_STOP_DRAINED, maximum, &effects) ||
        !Apply(handle, SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED, 0, &effects) ||
        effects.written != 1 || effects.values[0].type != SC_SOURCE_LIFECYCLE_EFFECT_REJECTED ||
        effects.values[0].rejection != SC_SOURCE_LIFECYCLE_REJECTION_GENERATION_EXHAUSTED ||
        effects.values[0].generation != 0) {
        return 16;
    }
    if (lifecycle::Apply(handle, {SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED, 1}, &effects) !=
        SC_INVALID_ARGUMENT) {
        return 17;
    }
    return lifecycle::Free(handle) == SC_OK ? 0 : 18;
}
