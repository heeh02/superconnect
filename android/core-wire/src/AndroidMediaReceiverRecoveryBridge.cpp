#include "AndroidMediaReceiverRecoveryBridge.h"

#include <new>

namespace recovery = superconnect::android_media_receiver_recovery;

extern "C" std::uint32_t sc_android_media_receiver_recovery_active_marker_v1(void) {
    return sc_media_receiver_free_v1(nullptr) == SC_OK ? SC_API_VERSION_V1 : 0;
}

std::uint32_t recovery::Marker() {
    return sc_android_media_receiver_recovery_active_marker_v1();
}

ScStatus recovery::New(std::uint64_t decoder_generation, Handle** output) {
    if (output == nullptr || decoder_generation == 0 || Marker() != SC_API_VERSION_V1) {
        return SC_INVALID_ARGUMENT;
    }
    *output = nullptr;
    auto* wrapper = new (std::nothrow) Handle{};
    if (wrapper == nullptr) return SC_INTERNAL_ERROR;
    ScMediaReceiverConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.decoder_generation = decoder_generation;
    const auto status = sc_media_receiver_new_v1(&config, &wrapper->receiver);
    if (status != SC_OK) {
        delete wrapper;
        return status;
    }
    *output = wrapper;
    return SC_OK;
}

ScStatus recovery::Apply(Handle* handle, const Event& input, Result* output) {
    if (handle == nullptr || handle->receiver == nullptr || output == nullptr) {
        return SC_INVALID_ARGUMENT;
    }
    ScMediaReceiverEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = input.type;
    event.keyframe = input.keyframe;
    event.decoder_generation = input.decoder_generation;
    event.stream_epoch = input.stream_epoch;
    event.recovery_id = input.recovery_id;
    event.source_frame_id = input.source_frame_id;
    ScMediaReceiverResultV1 result{};
    result.struct_size = sizeof(result);
    result.api_version = SC_API_VERSION_V1;
    const auto status = sc_media_receiver_apply_v1(handle->receiver, &event, &result);
    if (status != SC_OK) return status;
    output->kind = result.kind;
    output->reason = result.reason;
    output->decoder_generation = result.decoder_generation;
    output->stream_epoch = result.stream_epoch;
    output->recovery_id = result.recovery_id;
    output->source_frame_id = result.source_frame_id;
    return SC_OK;
}

ScStatus recovery::Free(Handle* handle) {
    if (handle == nullptr) return SC_INVALID_ARGUMENT;
    const auto status = sc_media_receiver_free_v1(handle->receiver);
    handle->receiver = nullptr;
    delete handle;
    return status;
}
