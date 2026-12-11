#include "CoreInputOwnershipActiveBridge.h"

#include <limits>

namespace superconnect::input_ownership {
namespace {

bool RuntimeAvailable() {
    uint32_t count = 0;
    return sc_input_ownership_new_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT &&
        sc_input_ownership_apply_v1(nullptr, nullptr, nullptr, 0, &count) ==
            SC_INVALID_ARGUMENT &&
        sc_input_ownership_snapshot_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT &&
        sc_input_ownership_free_v1(nullptr) == SC_OK;
}

} // namespace

InputOwnershipOwner::InputOwnershipOwner(const ScInputOwnershipConfigV1& config) {
    if (RuntimeAvailable()) (void)sc_input_ownership_new_v1(&config, &handle_);
}

InputOwnershipOwner::~InputOwnershipOwner() {
    (void)Close();
}

bool InputOwnershipOwner::IsOpen() const {
    return handle_ != nullptr;
}

ScStatus InputOwnershipOwner::Apply(const ScInputOwnershipEventV1& event,
                                    ScInputOwnershipEffectV1* effects,
                                    std::size_t capacity,
                                    uint32_t* count) {
    if (handle_ == nullptr || effects == nullptr || count == nullptr ||
        capacity < SC_INPUT_OWNERSHIP_MAX_EFFECTS ||
        capacity > std::numeric_limits<uint32_t>::max()) {
        return SC_INVALID_ARGUMENT;
    }
    return sc_input_ownership_apply_v1(handle_, &event, effects,
                                       static_cast<uint32_t>(capacity), count);
}

ScInputOwnershipSnapshotV1 InputOwnershipOwner::Snapshot() const {
    ScInputOwnershipSnapshotV1 snapshot{};
    snapshot.struct_size = sizeof(snapshot);
    snapshot.api_version = SC_API_VERSION_V1;
    if (handle_ == nullptr || sc_input_ownership_snapshot_v1(handle_, &snapshot) != SC_OK) {
        return {};
    }
    return snapshot;
}

ScStatus InputOwnershipOwner::Close() {
    ScInputOwnershipV1* handle = handle_;
    handle_ = nullptr;
    return handle == nullptr ? SC_OK : sc_input_ownership_free_v1(handle);
}

} // namespace superconnect::input_ownership

extern "C" uint32_t sc_harmony_input_ownership_active_marker_v1(void) {
    return superconnect::input_ownership::RuntimeAvailable() ? SC_API_VERSION_V1 : 0;
}
