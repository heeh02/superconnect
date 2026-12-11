#include "CoreListenerActiveBridge.h"

#include <limits>

namespace superconnect::listener {
namespace {

bool RuntimeAvailable() {
    std::uint32_t count = 0;
    return sc_listener_lifecycle_new_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT &&
        sc_listener_lifecycle_apply_v1(nullptr, nullptr, nullptr, 0, &count) ==
            SC_INVALID_ARGUMENT &&
        sc_listener_lifecycle_snapshot_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT &&
        sc_listener_lifecycle_free_v1(nullptr) == SC_OK;
}

} // namespace

ListenerOwner::ListenerOwner(const ScListenerLifecycleConfigV1& config) {
    if (RuntimeAvailable()) {
        (void)sc_listener_lifecycle_new_v1(&config, &handle_);
    }
}

ListenerOwner::~ListenerOwner() {
    (void)Close();
}

bool ListenerOwner::IsOpen() const {
    return handle_ != nullptr;
}

ScStatus ListenerOwner::Apply(const ScListenerLifecycleEventV1& event,
                              ScListenerLifecycleEffectV1* effects,
                              std::size_t capacity, std::uint32_t* count) {
    if (handle_ == nullptr || effects == nullptr || count == nullptr ||
        capacity < SC_LISTENER_MAX_EFFECTS ||
        capacity > std::numeric_limits<std::uint32_t>::max()) {
        return SC_INVALID_ARGUMENT;
    }
    return sc_listener_lifecycle_apply_v1(handle_, &event, effects,
                                           static_cast<std::uint32_t>(capacity), count);
}

ScListenerLifecycleSnapshotV1 ListenerOwner::Snapshot() const {
    ScListenerLifecycleSnapshotV1 snapshot{};
    snapshot.struct_size = sizeof(snapshot);
    snapshot.api_version = SC_API_VERSION_V1;
    if (handle_ == nullptr || sc_listener_lifecycle_snapshot_v1(handle_, &snapshot) != SC_OK) {
        return {};
    }
    return snapshot;
}

ScStatus ListenerOwner::Close() {
    ScListenerLifecycleV1* handle = handle_;
    handle_ = nullptr;
    return handle == nullptr ? SC_OK : sc_listener_lifecycle_free_v1(handle);
}

} // namespace superconnect::listener

extern "C" std::uint32_t sc_harmony_listener_active_marker_v1(void) {
    return superconnect::listener::RuntimeAvailable() ? SC_API_VERSION_V1 : 0;
}
