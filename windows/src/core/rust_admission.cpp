#include "core/rust_admission.hpp"

namespace superconnect {

RustAdmission::RustAdmission(std::uint32_t maxPending) {
    ScAdmissionConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.max_pending = maxPending;
    if (sc_admission_new_v1(&config, &handle_) != SC_OK) {
        handle_ = nullptr;
    }
}

RustAdmission::~RustAdmission() {
    close();
}

bool RustAdmission::available() const noexcept {
    return handle_ != nullptr;
}

ScStatus RustAdmission::apply(
    std::uint32_t kind,
    std::uint64_t owner,
    std::uint64_t token,
    RustAdmissionEffects& output
) noexcept {
    output = {};
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    ScAdmissionEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.kind = kind;
    event.owner = owner;
    event.token = token;
    std::size_t needed = 0;
    const auto status = sc_admission_apply_v1(
        handle_,
        &event,
        output.values.data(),
        output.values.size(),
        sizeof(ScAdmissionEffectV1),
        &output.count,
        &needed
    );
    if (status != SC_OK) output.count = 0;
    return status;
}

ScStatus RustAdmission::snapshot(ScAdmissionSnapshotV1& output) const noexcept {
    output = {};
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    return sc_admission_snapshot_v1(handle_, &output);
}

void RustAdmission::close() noexcept {
    if (handle_ == nullptr) return;
    static_cast<void>(sc_admission_free_v1(handle_));
    handle_ = nullptr;
}

}  // namespace superconnect

extern "C" std::uint32_t sc_windows_admission_active_marker_v1(void) {
    return 1;
}
