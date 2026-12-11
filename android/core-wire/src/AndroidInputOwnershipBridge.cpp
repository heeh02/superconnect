#include "AndroidInputOwnershipBridge.h"

#include <new>

extern "C" std::uint32_t sc_android_input_ownership_active_marker_v1(void) {
    return SC_API_VERSION_V1;
}

namespace superconnect::android_input_ownership {

ScStatus New(std::uint64_t first_action_id, Handle** output) {
    if (output == nullptr || first_action_id == 0) return SC_INVALID_ARGUMENT;
    *output = nullptr;
    auto* wrapper = new (std::nothrow) Handle{};
    if (wrapper == nullptr) return SC_INTERNAL_ERROR;
    ScInputOwnershipConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.first_action_id = first_action_id;
    const auto status = sc_input_ownership_new_v1(&config, &wrapper->ownership);
    if (status != SC_OK) {
        delete wrapper;
        return status;
    }
    *output = wrapper;
    return SC_OK;
}

ScStatus Apply(Handle* handle, const Event& input, Effects* output) {
    if (handle == nullptr || handle->ownership == nullptr || output == nullptr ||
        input.generation == 0) {
        return SC_INVALID_ARGUMENT;
    }
    ScInputOwnershipEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = input.type;
    event.value = input.value;
    event.generation = input.generation;
    event.sequence = input.sequence;
    event.driver_operation_id = input.driver_operation_id;
    event.remote_reset_id = input.remote_reset_id;
    *output = {};
    std::uint32_t written = 0;
    const auto status = sc_input_ownership_apply_v1(
        handle->ownership, &event, output->values.data(),
        static_cast<std::uint32_t>(output->values.size()), &written);
    if (status == SC_OK) output->written = written;
    return status;
}

ScStatus Snapshot(const Handle* handle, ScInputOwnershipSnapshotV1* output) {
    if (handle == nullptr || handle->ownership == nullptr || output == nullptr) {
        return SC_INVALID_ARGUMENT;
    }
    *output = {};
    output->struct_size = sizeof(*output);
    output->api_version = SC_API_VERSION_V1;
    return sc_input_ownership_snapshot_v1(handle->ownership, output);
}

ScStatus Free(Handle* handle) {
    if (handle == nullptr) return SC_INVALID_ARGUMENT;
    const auto status = sc_input_ownership_free_v1(handle->ownership);
    handle->ownership = nullptr;
    delete handle;
    return status;
}

}  // namespace superconnect::android_input_ownership
