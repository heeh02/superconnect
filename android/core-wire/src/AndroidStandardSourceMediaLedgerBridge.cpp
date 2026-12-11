#include "AndroidStandardSourceMediaLedgerBridge.h"

#include <new>

extern "C" std::uint32_t sc_android_standard_source_media_ledger_active_marker_v1(void) {
    return SC_API_VERSION_V1;
}

namespace superconnect::android_standard_media {

ScStatus New(std::uint32_t max_pending, std::uint64_t stream_generation,
             std::uint64_t first_token, Handle** output) {
    if (output == nullptr) return SC_INVALID_ARGUMENT;
    *output = nullptr;
    auto* wrapper = new (std::nothrow) Handle{};
    if (wrapper == nullptr) return SC_INTERNAL_ERROR;
    ScMediaLedgerConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.max_pending = max_pending;
    config.stream_generation = stream_generation;
    config.first_token = first_token;
    const auto status = sc_media_ledger_new_v1(&config, &wrapper->ledger);
    if (status != SC_OK) {
        delete wrapper;
        return status;
    }
    *output = wrapper;
    return SC_OK;
}

ScStatus Apply(Handle* handle, const ScMediaLedgerEventV1& event,
               ScMediaLedgerOutcomeV1* output) {
    if (handle == nullptr || handle->ledger == nullptr || output == nullptr) {
        return SC_INVALID_ARGUMENT;
    }
    *output = {};
    output->struct_size = sizeof(*output);
    output->api_version = SC_API_VERSION_V1;
    return sc_media_ledger_apply_v1(handle->ledger, &event, output);
}

ScStatus Snapshot(Handle* handle, ScMediaLedgerSnapshotV1* output) {
    if (handle == nullptr || handle->ledger == nullptr || output == nullptr) {
        return SC_INVALID_ARGUMENT;
    }
    *output = {};
    output->struct_size = sizeof(*output);
    output->api_version = SC_API_VERSION_V1;
    return sc_media_ledger_snapshot_v1(handle->ledger, output);
}

ScStatus Free(Handle* handle) {
    if (handle == nullptr) return SC_INVALID_ARGUMENT;
    const auto status = sc_media_ledger_free_v1(handle->ledger);
    handle->ledger = nullptr;
    delete handle;
    return status;
}

}  // namespace superconnect::android_standard_media
