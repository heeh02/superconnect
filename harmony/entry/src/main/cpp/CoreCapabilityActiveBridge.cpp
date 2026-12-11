#include "CoreCapabilityActiveBridge.h"

namespace superconnect::capability {
namespace {

bool RuntimeAvailable() {
    std::size_t count = 0;
    return sc_capability_negotiation_new_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT &&
        sc_capability_negotiation_apply_v1(nullptr, nullptr, nullptr, 0, &count) ==
            SC_INVALID_ARGUMENT &&
        sc_capability_negotiation_snapshot_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT &&
        sc_capability_negotiation_free_v1(nullptr) == SC_OK;
}

} // namespace

CapabilityOwner::CapabilityOwner(const ScCapabilityConfigV1& config) {
    if (RuntimeAvailable()) {
        (void)sc_capability_negotiation_new_v1(&config, &handle_);
    }
}

CapabilityOwner::~CapabilityOwner() {
    (void)Close();
}

bool CapabilityOwner::IsOpen() const {
    return handle_ != nullptr;
}

ScStatus CapabilityOwner::Apply(const ScCapabilityEventV1& event,
                                ScCapabilityEffectV1* effects,
                                std::size_t capacity, std::size_t* count) {
    if (handle_ == nullptr || effects == nullptr || count == nullptr ||
        capacity < SC_CAPABILITY_MAX_EFFECTS_V1) {
        return SC_INVALID_ARGUMENT;
    }
    return sc_capability_negotiation_apply_v1(handle_, &event, effects, capacity, count);
}

ScCapabilitySnapshotV1 CapabilityOwner::Snapshot() const {
    ScCapabilitySnapshotV1 snapshot{};
    snapshot.struct_size = sizeof(snapshot);
    snapshot.api_version = SC_API_VERSION_V1;
    if (handle_ == nullptr || sc_capability_negotiation_snapshot_v1(handle_, &snapshot) != SC_OK) {
        return {};
    }
    return snapshot;
}

ScStatus CapabilityOwner::Close() {
    ScCapabilityNegotiationV1* handle = handle_;
    handle_ = nullptr;
    return handle == nullptr ? SC_OK : sc_capability_negotiation_free_v1(handle);
}

} // namespace superconnect::capability

extern "C" std::uint32_t sc_harmony_capability_active_marker_v1(void) {
    return superconnect::capability::RuntimeAvailable() ? SC_API_VERSION_V1 : 0;
}
