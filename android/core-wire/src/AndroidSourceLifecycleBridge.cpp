#include "AndroidSourceLifecycleBridge.h"

#include <limits>
#include <new>

namespace {

bool RuntimeAvailable() {
    ScSourceLifecycleSnapshotV1 snapshot{};
    snapshot.struct_size = sizeof(snapshot);
    snapshot.api_version = SC_API_VERSION_V1;
    std::uint32_t accepted = 0;
    return sc_source_lifecycle_new_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT &&
        sc_source_lifecycle_apply_v1(nullptr, nullptr, nullptr, 0, nullptr) ==
            SC_INVALID_ARGUMENT &&
        sc_source_lifecycle_accepts_callback_v1(nullptr, 1, &accepted) ==
            SC_INVALID_ARGUMENT &&
        sc_source_lifecycle_snapshot_v1(nullptr, &snapshot) == SC_INVALID_ARGUMENT &&
        sc_source_lifecycle_free_v1(nullptr) == SC_OK;
}

}  // namespace

extern "C" std::uint32_t sc_android_standard_source_lifecycle_active_marker_v1(void) {
    return RuntimeAvailable() ? SC_API_VERSION_V1 : 0;
}

namespace superconnect::android_source_lifecycle {

ScStatus New(std::uint64_t first_generation, Handle** output) {
    if (output == nullptr || first_generation == 0 || !RuntimeAvailable()) {
        return SC_INVALID_ARGUMENT;
    }
    *output = nullptr;
    auto* wrapper = new (std::nothrow) Handle{};
    if (wrapper == nullptr) return SC_INTERNAL_ERROR;
    ScSourceLifecycleConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.first_generation = first_generation;
    const auto status = sc_source_lifecycle_new_v1(&config, &wrapper->lifecycle);
    if (status != SC_OK) {
        delete wrapper;
        return status;
    }
    *output = wrapper;
    return SC_OK;
}

ScStatus Apply(Handle* handle, const Event& input, Effects* output, std::size_t capacity) {
    if (handle == nullptr || handle->lifecycle == nullptr || output == nullptr ||
        capacity > output->values.size() || capacity > std::numeric_limits<std::uint32_t>::max()) {
        return SC_INVALID_ARGUMENT;
    }
    ScSourceLifecycleEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = input.type;
    event.generation = input.generation;
    output->values = {};
    output->written = 0;
    output->required = 0;
    std::uint32_t count = 0;
    const auto status = sc_source_lifecycle_apply_v1(
        handle->lifecycle, &event, output->values.data(), static_cast<std::uint32_t>(capacity),
        &count);
    if (status == SC_OK) output->written = count;
    if (status == SC_BUFFER_TOO_SMALL) output->required = count;
    return status;
}

ScStatus AcceptsCallback(const Handle* handle, std::uint64_t generation, bool* output) {
    if (handle == nullptr || handle->lifecycle == nullptr || generation == 0 || output == nullptr) {
        return SC_INVALID_ARGUMENT;
    }
    *output = false;
    std::uint32_t accepted = 0;
    const auto status = sc_source_lifecycle_accepts_callback_v1(
        handle->lifecycle, generation, &accepted);
    if (status != SC_OK) return status;
    if (accepted > 1) return SC_INTERNAL_ERROR;
    *output = accepted == 1;
    return SC_OK;
}

ScStatus Snapshot(const Handle* handle, ScSourceLifecycleSnapshotV1* output) {
    if (handle == nullptr || handle->lifecycle == nullptr || output == nullptr) {
        return SC_INVALID_ARGUMENT;
    }
    *output = {};
    output->struct_size = sizeof(*output);
    output->api_version = SC_API_VERSION_V1;
    return sc_source_lifecycle_snapshot_v1(handle->lifecycle, output);
}

ScStatus Free(Handle* handle) {
    if (handle == nullptr) return SC_INVALID_ARGUMENT;
    // The raw ABI consumes every non-null aligned handle; the wrapper is consume-once too.
    const auto status = sc_source_lifecycle_free_v1(handle->lifecycle);
    handle->lifecycle = nullptr;
    delete handle;
    return status;
}

}  // namespace superconnect::android_source_lifecycle
