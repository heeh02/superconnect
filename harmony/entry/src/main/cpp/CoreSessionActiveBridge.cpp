#include "CoreSessionActiveBridge.h"

#include <limits>

namespace superconnect::session {
namespace {

bool RuntimeAvailable() {
    uint32_t count = 0;
    uint32_t needed = 0;
    return sc_session_new_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT &&
        sc_session_apply_v1(nullptr, nullptr, nullptr, 0, &count, &needed) ==
            SC_INVALID_ARGUMENT &&
        sc_session_snapshot_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT &&
        sc_session_free_v1(nullptr) == SC_OK;
}

} // namespace

SessionOwner::SessionOwner(const ScSessionConfigV1& config) {
    if (RuntimeAvailable()) {
        (void)sc_session_new_v1(&config, &handle_);
    }
}

SessionOwner::~SessionOwner() {
    (void)Close();
}

bool SessionOwner::IsOpen() const {
    return handle_ != nullptr;
}

ScStatus SessionOwner::Apply(const ScSessionEventV1& event, ScSessionEffectV1* effects,
                             std::size_t capacity, uint32_t* count) {
    if (handle_ == nullptr || effects == nullptr || count == nullptr ||
        capacity < SC_SESSION_MAX_EFFECTS_V1 ||
        capacity > std::numeric_limits<uint32_t>::max()) {
        return SC_INVALID_ARGUMENT;
    }
    uint32_t needed = 0;
    return sc_session_apply_v1(handle_, &event, effects, static_cast<uint32_t>(capacity),
                               count, &needed);
}

ScSessionSnapshotV1 SessionOwner::Snapshot() const {
    ScSessionSnapshotV1 snapshot{};
    snapshot.struct_size = sizeof(snapshot);
    snapshot.api_version = SC_API_VERSION_V1;
    if (handle_ == nullptr || sc_session_snapshot_v1(handle_, &snapshot) != SC_OK) {
        return {};
    }
    return snapshot;
}

ScStatus SessionOwner::Close() {
    ScSessionV1* handle = handle_;
    handle_ = nullptr;
    return handle == nullptr ? SC_OK : sc_session_free_v1(handle);
}

} // namespace superconnect::session

extern "C" uint32_t sc_harmony_session_active_marker_v1(void) {
    return superconnect::session::RuntimeAvailable() ? SC_API_VERSION_V1 : 0;
}
