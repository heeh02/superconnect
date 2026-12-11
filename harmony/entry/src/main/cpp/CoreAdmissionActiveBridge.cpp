#include "CoreAdmissionActiveBridge.h"

namespace superconnect::admission {

AdmissionOwner::AdmissionOwner(uint32_t maxPending) {
    ScAdmissionConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.max_pending = maxPending;
    if (sc_admission_new_v1(&config, &handle_) != SC_OK) {
        handle_ = nullptr;
    }
}

AdmissionOwner::~AdmissionOwner() { Close(); }

bool AdmissionOwner::IsOpen() const { return handle_ != nullptr; }

ScStatus AdmissionOwner::Apply(uint32_t kind, uint64_t owner, uint64_t token,
                               EffectBatch* output) {
    if (handle_ == nullptr || output == nullptr) return SC_INVALID_ARGUMENT;
    output->count = 0;
    ScAdmissionEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.kind = kind;
    event.owner = owner;
    event.token = token;
    std::size_t needed = 0;
    return sc_admission_apply_v1(
        handle_, &event, output->values.data(), output->values.size(),
        sizeof(ScAdmissionEffectV1), &output->count, &needed);
}

ScStatus AdmissionOwner::Snapshot(ScAdmissionSnapshotV1* output) const {
    if (handle_ == nullptr || output == nullptr) return SC_INVALID_ARGUMENT;
    *output = {};
    output->struct_size = sizeof(*output);
    output->api_version = SC_API_VERSION_V1;
    return sc_admission_snapshot_v1(handle_, output);
}

void AdmissionOwner::Close() {
    if (handle_ == nullptr) return;
    static_cast<void>(sc_admission_free_v1(handle_));
    handle_ = nullptr;
}

} // namespace superconnect::admission

extern "C" uint32_t sc_harmony_admission_active_marker_v1(void) { return 1; }
