#include "AndroidStandardSourceMediaRecoveryBridge.h"

#include <new>

namespace recovery = superconnect::android_standard_media_recovery;

extern "C" std::uint32_t sc_android_standard_source_media_recovery_active_marker_v1(void) {
    return sc_media_recovery_free_v1(nullptr) == SC_OK ? SC_API_VERSION_V1 : 0;
}

std::uint32_t recovery::Marker() {
    return sc_android_standard_source_media_recovery_active_marker_v1();
}

ScStatus recovery::New(std::uint64_t generation, std::uint32_t max_attempts,
                       std::uint64_t first_recovery_id, std::uint64_t first_timer_id,
                       Handle** output) {
    if (output == nullptr || generation == 0 || first_recovery_id == 0 ||
        first_timer_id == 0 || max_attempts == 0 ||
        max_attempts > SC_MEDIA_RECOVERY_MAX_ATTEMPTS || Marker() != SC_API_VERSION_V1) {
        return SC_INVALID_ARGUMENT;
    }
    *output = nullptr;
    auto* wrapper = new (std::nothrow) Handle{};
    if (wrapper == nullptr) return SC_INTERNAL_ERROR;
    ScMediaRecoveryConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.barrier = SC_MEDIA_RECOVERY_BARRIER_RECEIVER_OUTPUT;
    config.max_attempts = max_attempts;
    config.stream_generation = generation;
    config.first_recovery_id = first_recovery_id;
    config.first_timer_id = first_timer_id;
    const auto status = sc_media_recovery_new_v1(&config, &wrapper->recovery);
    if (status != SC_OK) {
        delete wrapper;
        return status;
    }
    *output = wrapper;
    return SC_OK;
}

ScStatus recovery::Apply(Handle* handle, const Event& input, Effects* output) {
    if (handle == nullptr || handle->recovery == nullptr || output == nullptr) {
        return SC_INVALID_ARGUMENT;
    }
    ScMediaRecoveryEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = input.type;
    event.generation = input.generation;
    event.recovery_id = input.recovery_id;
    event.timer_id = input.timer_id;
    event.source_frame_id = input.source_frame_id;
    output->values = {};
    output->written = 0;
    std::uint32_t count = 0;
    const auto status = sc_media_recovery_apply_v1(
        handle->recovery, &event, output->values.data(), output->values.size(), &count);
    if (status == SC_OK) output->written = count;
    return status;
}

ScStatus recovery::Snapshot(const Handle* handle, ScMediaRecoverySnapshotV1* output) {
    if (handle == nullptr || handle->recovery == nullptr || output == nullptr) {
        return SC_INVALID_ARGUMENT;
    }
    *output = {};
    output->struct_size = sizeof(*output);
    output->api_version = SC_API_VERSION_V1;
    return sc_media_recovery_snapshot_v1(handle->recovery, output);
}

ScStatus recovery::Free(Handle* handle) {
    if (handle == nullptr) return SC_INVALID_ARGUMENT;
    const auto status = sc_media_recovery_free_v1(handle->recovery);
    handle->recovery = nullptr;
    delete handle;
    return status;
}

ScStatus recovery::EncodeWire(std::uint32_t message_type, std::uint64_t generation,
                              std::uint64_t recovery_id, std::uint64_t source_frame_id,
                              std::vector<std::uint8_t>* output) {
    if (output == nullptr) return SC_INVALID_ARGUMENT;
    ScMediaRecoveryWireV1 value{};
    value.struct_size = sizeof(value);
    value.api_version = SC_API_VERSION_V1;
    value.message_type = message_type;
    value.generation = generation;
    value.recovery_id = recovery_id;
    value.source_frame_id = source_frame_id;
    std::size_t needed = 0;
    if (sc_media_recovery_wire_encode_v1(&value, nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL ||
        needed == 0 || needed > 512) {
        return SC_INVALID_ARGUMENT;
    }
    output->assign(needed, 0);
    if (sc_media_recovery_wire_encode_v1(&value, output->data(), output->size(), &needed) != SC_OK ||
        needed != output->size()) {
        output->clear();
        return SC_INVALID_ARGUMENT;
    }
    return SC_OK;
}

ScStatus recovery::DecodeWire(const std::uint8_t* input, std::size_t length,
                              ScMediaRecoveryWireV1* output) {
    if (output == nullptr || (input == nullptr && length != 0)) return SC_INVALID_ARGUMENT;
    *output = {};
    output->struct_size = sizeof(*output);
    output->api_version = SC_API_VERSION_V1;
    return sc_media_recovery_wire_decode_v1(input, length, output);
}
