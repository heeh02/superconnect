#include "CoreCapabilityIntentV2ActiveBridge.h"

namespace superconnect::capability_intent_v2 {
namespace {

bool RuntimeAvailable() {
    std::size_t count = 0;
    return sc_capability_intent_negotiation_new_v2(nullptr, nullptr) == SC_INVALID_ARGUMENT &&
        sc_capability_intent_negotiation_apply_v2(nullptr, nullptr, nullptr, 0, &count) ==
            SC_INVALID_ARGUMENT &&
        sc_capability_intent_negotiation_snapshot_v2(nullptr, nullptr) == SC_INVALID_ARGUMENT &&
        sc_capability_intent_negotiation_free_v2(nullptr) == SC_OK;
}

} // namespace

ActiveOwner::ActiveOwner(const ScCapabilityIntentConfigV2& config) {
    if (RuntimeAvailable()) {
        (void)sc_capability_intent_negotiation_new_v2(&config, &handle_);
    }
}

ActiveOwner::~ActiveOwner() {
    (void)Close();
}

bool ActiveOwner::IsOpen() const {
    return handle_ != nullptr;
}

ScStatus ActiveOwner::Apply(const ScCapabilityIntentEventV2& event,
                            ScCapabilityIntentEffectV2* effects,
                            std::size_t capacity, std::size_t* count) {
    if (handle_ == nullptr || effects == nullptr || count == nullptr) {
        return SC_INVALID_ARGUMENT;
    }
    return sc_capability_intent_negotiation_apply_v2(
        handle_, &event, effects, capacity, count);
}

ScCapabilityIntentSnapshotV2 ActiveOwner::Snapshot() const {
    ScCapabilityIntentSnapshotV2 snapshot{};
    snapshot.struct_size = sizeof(snapshot);
    snapshot.api_version = SC_CAPABILITY_INTENT_API_VERSION_V2;
    if (handle_ == nullptr ||
        sc_capability_intent_negotiation_snapshot_v2(handle_, &snapshot) != SC_OK) {
        return {};
    }
    return snapshot;
}

ScStatus ActiveOwner::Close() {
    ScCapabilityIntentNegotiationV2* handle = handle_;
    handle_ = nullptr;
    return handle == nullptr ? SC_OK : sc_capability_intent_negotiation_free_v2(handle);
}

} // namespace superconnect::capability_intent_v2

extern "C" std::uint32_t sc_harmony_capability_intent_v2_active_marker_v2(void) {
    return superconnect::capability_intent_v2::RuntimeAvailable()
        ? SC_CAPABILITY_INTENT_API_VERSION_V2
        : 0;
}
