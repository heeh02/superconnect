#include "AndroidStandardSourceConnectionRecoveryBridge.h"

#include <new>

namespace recovery = superconnect::android_standard_recovery;

extern "C" std::uint32_t sc_android_standard_connection_recovery_active_marker_v1(void) {
    return sc_connection_recovery_free_v1(nullptr) == SC_OK ? SC_API_VERSION_V1 : 0;
}

std::uint32_t recovery::Marker() {
    return sc_android_standard_connection_recovery_active_marker_v1();
}

ScStatus recovery::New(std::uint64_t first_request_id, Handle** output) {
    if (output == nullptr || first_request_id == 0 || Marker() != SC_API_VERSION_V1) {
        return SC_INVALID_ARGUMENT;
    }
    *output = nullptr;
    auto* wrapper = new (std::nothrow) Handle{};
    if (wrapper == nullptr) return SC_INTERNAL_ERROR;
    ScConnectionRecoveryConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.retry_delay_count = SC_CONNECTION_MAX_BACKOFF_STEPS;
    config.recovery_window_ms = 120000;
    config.first_request_id = first_request_id;
    const std::uint64_t delays[SC_CONNECTION_MAX_BACKOFF_STEPS] = {
        250, 500, 1000, 2000, 5000, 10000, 10000, 10000,
    };
    for (std::size_t index = 0; index < SC_CONNECTION_MAX_BACKOFF_STEPS; ++index) {
        config.retry_delays_ms[index] = delays[index];
    }
    const auto status = sc_connection_recovery_new_v1(&config, &wrapper->recovery);
    if (status != SC_OK) { delete wrapper; return status; }
    *output = wrapper;
    return SC_OK;
}

ScStatus recovery::Apply(Handle* handle, const Event& input, Effects* output) {
    if (handle == nullptr || handle->recovery == nullptr || output == nullptr) {
        return SC_INVALID_ARGUMENT;
    }
    ScConnectionRecoveryEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = input.type;
    event.value = input.value;
    event.generation = input.generation;
    event.endpoint_id = input.endpoint_id;
    event.attempt_id = input.attempt_id;
    event.timer_token = input.timer_token;
    event.session_generation = input.session_generation;
    output->values = {};
    output->written = 0;
    std::uint32_t count = 0;
    const auto status = sc_connection_recovery_apply_v1(
        handle->recovery, &event, output->values.data(), output->values.size(), &count);
    if (status == SC_OK) output->written = count;
    return status;
}

ScStatus recovery::Snapshot(const Handle* handle, ScConnectionRecoverySnapshotV1* output) {
    if (handle == nullptr || handle->recovery == nullptr || output == nullptr) {
        return SC_INVALID_ARGUMENT;
    }
    *output = {};
    output->struct_size = sizeof(*output);
    output->api_version = SC_API_VERSION_V1;
    return sc_connection_recovery_snapshot_v1(handle->recovery, output);
}

ScStatus recovery::Free(Handle* handle) {
    if (handle == nullptr) return SC_INVALID_ARGUMENT;
    // The raw ABI consumes every non-null aligned handle; never expose this wrapper again.
    const auto status = sc_connection_recovery_free_v1(handle->recovery);
    handle->recovery = nullptr;
    delete handle;
    return status;
}
