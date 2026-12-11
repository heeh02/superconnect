#include "AndroidListenerLifecycleBridge.h"

#include <new>

namespace superconnect::android_listener {

ScStatus New(const std::uint64_t* retry_delays_ms, std::size_t retry_delay_count,
             Handle** output) {
    if (output == nullptr || retry_delays_ms == nullptr || retry_delay_count == 0 ||
        retry_delay_count > SC_LISTENER_MAX_BACKOFF_STEPS) {
        return SC_INVALID_ARGUMENT;
    }
    *output = nullptr;
    ScListenerLifecycleConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.wired_enabled = 1;
    config.retry_delay_count = static_cast<std::uint32_t>(retry_delay_count);
    config.first_operation_id = 1;
    for (std::size_t index = 0; index < retry_delay_count; ++index) {
        config.retry_delays_ms[index] = retry_delays_ms[index];
    }
    auto* wrapper = new (std::nothrow) Handle{};
    if (wrapper == nullptr) return SC_INTERNAL_ERROR;
    const auto status = sc_listener_lifecycle_new_v1(&config, &wrapper->lifecycle);
    if (status != SC_OK) {
        delete wrapper;
        return status;
    }
    *output = wrapper;
    return SC_OK;
}

ScStatus Apply(Handle* handle, const Event& input, Effects* output) {
    if (handle == nullptr || handle->lifecycle == nullptr || output == nullptr) {
        return SC_INVALID_ARGUMENT;
    }
    ScListenerLifecycleEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = input.type;
    event.route = input.route;
    event.endpoint_generation = input.endpoint_generation;
    event.attempt_id = input.attempt_id;
    event.timer_token = input.timer_token;
    output->values = {};
    output->written = 0;
    std::uint32_t written = 0;
    const auto status = sc_listener_lifecycle_apply_v1(
        handle->lifecycle, &event, output->values.data(), output->values.size(), &written);
    if (status == SC_OK) output->written = written;
    return status;
}

ScStatus Snapshot(Handle* handle, ScListenerLifecycleSnapshotV1* output) {
    if (handle == nullptr || handle->lifecycle == nullptr || output == nullptr) {
        return SC_INVALID_ARGUMENT;
    }
    *output = {};
    output->struct_size = sizeof(*output);
    output->api_version = SC_API_VERSION_V1;
    return sc_listener_lifecycle_snapshot_v1(handle->lifecycle, output);
}

ScStatus Free(Handle* handle) {
    if (handle == nullptr) return SC_INVALID_ARGUMENT;
    const auto status = sc_listener_lifecycle_free_v1(handle->lifecycle);
    handle->lifecycle = nullptr;
    delete handle;
    return status;
}

}  // namespace superconnect::android_listener
