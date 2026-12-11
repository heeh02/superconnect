#include "core/rust_input_ownership.hpp"

namespace superconnect {

RustInputOwnership::RustInputOwnership(std::uint64_t firstActionId) noexcept {
    ScInputOwnershipConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.first_action_id = firstActionId;
    if (sc_input_ownership_new_v1(&config, &handle_) != SC_OK) handle_ = nullptr;
}

RustInputOwnership::~RustInputOwnership() {
    close();
}

bool RustInputOwnership::available() const noexcept {
    return handle_ != nullptr;
}

ScStatus RustInputOwnership::apply(
    const RustInputOwnershipEvent& input,
    RustInputOwnershipEffectBatch& output
) noexcept {
    output = {};
    if (handle_ == nullptr || input.generation == 0) return SC_INVALID_ARGUMENT;
    ScInputOwnershipEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = input.type;
    event.value = input.value;
    event.generation = input.generation;
    event.sequence = input.sequence;
    event.driver_operation_id = input.driverOperationId;
    event.remote_reset_id = input.remoteResetId;
    std::uint32_t count = 0;
    const auto status = sc_input_ownership_apply_v1(
        handle_, &event, output.values.data(),
        static_cast<std::uint32_t>(output.values.size()), &count
    );
    if (status != SC_OK || count > output.values.size()) {
        output = {};
        return status == SC_OK ? SC_INTERNAL_ERROR : status;
    }
    output.count = count;
    return SC_OK;
}

ScStatus RustInputOwnership::snapshot(ScInputOwnershipSnapshotV1& output) const noexcept {
    output = {};
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    return sc_input_ownership_snapshot_v1(handle_, &output);
}

void RustInputOwnership::close() noexcept {
    if (handle_ == nullptr) return;
    static_cast<void>(sc_input_ownership_free_v1(handle_));
    handle_ = nullptr;
}

}  // namespace superconnect

extern "C" SC_WINDOWS_INPUT_EXPORT std::uint32_t
sc_windows_input_ownership_active_marker_v1(void) {
    return 1;
}
