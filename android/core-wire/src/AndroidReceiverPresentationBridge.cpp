#include "AndroidReceiverPresentationBridge.h"

#include <new>

namespace {

bool RuntimeAvailable() {
    ScReceiverPresentationUpdateV1 update{};
    update.struct_size = sizeof(update);
    update.api_version = SC_API_VERSION_V1;
    return sc_receiver_presentation_new_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT &&
        sc_receiver_presentation_apply_v1(nullptr, nullptr, &update) == SC_INVALID_ARGUMENT &&
        sc_receiver_presentation_snapshot_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT &&
        sc_receiver_presentation_free_v1(nullptr) == SC_OK;
}

}  // namespace

extern "C" std::uint32_t sc_android_receiver_presentation_active_marker_v1(void) {
    return RuntimeAvailable() ? SC_API_VERSION_V1 : 0;
}

namespace superconnect::android_receiver_presentation {

ScStatus New(bool input_return_supported, Handle** output) {
    if (output == nullptr || !RuntimeAvailable()) return SC_INVALID_ARGUMENT;
    *output = nullptr;
    auto* wrapper = new (std::nothrow) Handle{};
    if (wrapper == nullptr) return SC_INTERNAL_ERROR;
    ScReceiverPresentationConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.input_return_supported = input_return_supported ? 1U : 0U;
    config.initial_control = input_return_supported
        ? SC_RECEIVER_PRESENTATION_CONTROL_LOCAL
        : SC_RECEIVER_PRESENTATION_CONTROL_UNAVAILABLE;
    const auto status = sc_receiver_presentation_new_v1(&config, &wrapper->presentation);
    if (status != SC_OK) {
        delete wrapper;
        return status;
    }
    *output = wrapper;
    return SC_OK;
}

ScStatus Apply(Handle* handle, const Event& input, ScReceiverPresentationUpdateV1* output) {
    if (handle == nullptr || handle->presentation == nullptr || output == nullptr) {
        return SC_INVALID_ARGUMENT;
    }
    ScReceiverPresentationEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = input.type;
    event.reason = input.reason;
    event.first = input.first;
    event.second = input.second;
    event.third = input.third;
    event.flags = input.flags;
    event.generation = input.generation;
    event.revision = input.revision;
    *output = {};
    output->struct_size = sizeof(*output);
    output->api_version = SC_API_VERSION_V1;
    return sc_receiver_presentation_apply_v1(handle->presentation, &event, output);
}

ScStatus Snapshot(const Handle* handle, ScReceiverPresentationSnapshotV1* output) {
    if (handle == nullptr || handle->presentation == nullptr || output == nullptr) {
        return SC_INVALID_ARGUMENT;
    }
    *output = {};
    output->struct_size = sizeof(*output);
    output->api_version = SC_API_VERSION_V1;
    return sc_receiver_presentation_snapshot_v1(handle->presentation, output);
}

ScStatus Free(Handle* handle) {
    if (handle == nullptr) return SC_INVALID_ARGUMENT;
    const auto status = sc_receiver_presentation_free_v1(handle->presentation);
    handle->presentation = nullptr;
    delete handle;
    return status;
}

}  // namespace superconnect::android_receiver_presentation
