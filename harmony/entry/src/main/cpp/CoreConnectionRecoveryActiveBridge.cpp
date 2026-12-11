#include "CoreConnectionRecoveryActiveBridge.h"

#include "superconnect_core.h"

namespace superconnect::source_recovery {
namespace {

bool RuntimeAvailable() {
    ScConnectionRecoveryConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.retry_delay_count = 1;
    config.recovery_window_ms = 1000;
    config.first_request_id = 1;
    config.retry_delays_ms[0] = 1;
    ScConnectionRecoveryV1* recovery = nullptr;
    if (sc_connection_recovery_new_v1(&config, &recovery) != SC_OK || recovery == nullptr) {
        return false;
    }
    ScConnectionRecoveryEffectV1 effects[SC_CONNECTION_MAX_EFFECTS]{};
    ScConnectionRecoveryEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = SC_CONNECTION_EVENT_START;
    std::uint32_t count = 0;
    const ScStatus applied = sc_connection_recovery_apply_v1(
        recovery, &event, effects, SC_CONNECTION_MAX_EFFECTS, &count);
    const ScStatus freed = sc_connection_recovery_free_v1(recovery);
    return applied == SC_OK && freed == SC_OK && count > 0;
}

} // namespace

ConnectionOwner::ConnectionOwner(const ScConnectionRecoveryConfigV1& config) {
    if (RuntimeAvailable()) {
        (void)sc_connection_recovery_new_v1(&config, &handle_);
    }
}

ConnectionOwner::~ConnectionOwner() { static_cast<void>(Close()); }

bool ConnectionOwner::IsOpen() const { return handle_ != nullptr; }

ScStatus ConnectionOwner::Apply(const ScConnectionRecoveryEventV1& event,
                                ScConnectionRecoveryEffectV1* effects,
                                std::size_t capacity, std::uint32_t* count) {
    if (handle_ == nullptr || effects == nullptr || count == nullptr ||
        capacity < SC_CONNECTION_MAX_EFFECTS) {
        return SC_INVALID_ARGUMENT;
    }
    return sc_connection_recovery_apply_v1(handle_, &event, effects,
                                           static_cast<std::uint32_t>(capacity), count);
}

ScConnectionRecoverySnapshotV1 ConnectionOwner::Snapshot() const {
    ScConnectionRecoverySnapshotV1 snapshot{};
    snapshot.struct_size = sizeof(snapshot);
    snapshot.api_version = SC_API_VERSION_V1;
    if (handle_ == nullptr || sc_connection_recovery_snapshot_v1(handle_, &snapshot) != SC_OK) {
        return {};
    }
    return snapshot;
}

ScStatus ConnectionOwner::Close() {
    ScConnectionRecoveryV1* handle = handle_;
    handle_ = nullptr;
    return handle == nullptr ? SC_OK : sc_connection_recovery_free_v1(handle);
}

} // namespace superconnect::source_recovery

extern "C" std::uint32_t sc_harmony_connection_recovery_active_marker_v1(void) {
    return superconnect::source_recovery::RuntimeAvailable() ? SC_API_VERSION_V1 : 0;
}
