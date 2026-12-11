#include "AndroidReceiverProgressBridge.h"

#include <new>

extern "C" std::uint32_t sc_android_receiver_progress_active_marker_v1(void) {
    return SC_API_VERSION_V1;
}

namespace superconnect::android_receiver_progress {

ScStatus New(std::uint32_t max_tracked_frames, std::uint64_t session_generation,
             std::uint64_t started_at_us, Handle** output) {
    if (output == nullptr) return SC_INVALID_ARGUMENT;
    *output = nullptr;
    auto* wrapper = new (std::nothrow) Handle{};
    if (wrapper == nullptr) return SC_INTERNAL_ERROR;
    ScReceiverProgressConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.max_tracked_frames = max_tracked_frames;
    config.session_generation = session_generation;
    config.started_at_us = started_at_us;
    const auto status = sc_receiver_progress_new_v1(&config, &wrapper->progress);
    if (status != SC_OK) {
        delete wrapper;
        return status;
    }
    *output = wrapper;
    return SC_OK;
}

ScStatus Apply(Handle* handle, const Event& input, ScReceiverProgressEffectV1* output) {
    if (handle == nullptr || handle->progress == nullptr || output == nullptr) {
        return SC_INVALID_ARGUMENT;
    }
    ScReceiverProgressEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = input.type;
    event.anchor = input.anchor ? 1U : 0U;
    event.fatal_reason = input.fatal_reason;
    event.session_generation = input.session_generation;
    event.source_frame_id = input.source_frame_id;
    event.observed_at_us = input.observed_at_us;
    *output = {};
    output->struct_size = sizeof(*output);
    output->api_version = SC_API_VERSION_V1;
    return sc_receiver_progress_apply_v1(handle->progress, &event, output);
}

ScStatus Snapshot(Handle* handle, std::uint64_t observed_at_us,
                  ScReceiverProgressSnapshotV1* output) {
    if (handle == nullptr || handle->progress == nullptr || output == nullptr) {
        return SC_INVALID_ARGUMENT;
    }
    *output = {};
    output->struct_size = sizeof(*output);
    output->api_version = SC_API_VERSION_V1;
    return sc_receiver_progress_snapshot_v1(handle->progress, observed_at_us, output);
}

ScStatus Free(Handle* handle) {
    if (handle == nullptr) return SC_INVALID_ARGUMENT;
    const auto status = sc_receiver_progress_free_v1(handle->progress);
    handle->progress = nullptr;
    delete handle;
    return status;
}

}  // namespace superconnect::android_receiver_progress
