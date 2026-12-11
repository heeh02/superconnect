#include "CoreMediaRecoveryActiveBridge.h"

#include "superconnect_core.h"

namespace superconnect::source_recovery {
namespace {

bool RuntimeAvailable() {
    ScMediaRecoveryConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.barrier = SC_MEDIA_RECOVERY_BARRIER_RECEIVER_OUTPUT;
    config.max_attempts = 3;
    config.stream_generation = 1;
    config.first_recovery_id = 1;
    config.first_timer_id = 1;
    ScMediaRecoveryV1* recovery = nullptr;
    if (sc_media_recovery_new_v1(&config, &recovery) != SC_OK || recovery == nullptr) return 0;
    ScMediaRecoveryEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED;
    event.generation = 1;
    ScMediaRecoveryEffectV1 effects[SC_MEDIA_RECOVERY_MAX_EFFECTS]{};
    std::uint32_t count = 0;
    const ScStatus applied = sc_media_recovery_apply_v1(
        recovery, &event, effects, SC_MEDIA_RECOVERY_MAX_EFFECTS, &count);
    const ScStatus freed = sc_media_recovery_free_v1(recovery);
    return applied == SC_OK && freed == SC_OK && count == 3 &&
        effects[0].type == SC_MEDIA_RECOVERY_EFFECT_PAUSE_AUXILIARY;
}

} // namespace

MediaOwner::MediaOwner(const ScMediaRecoveryConfigV1& config) {
    if (RuntimeAvailable()) {
        (void)sc_media_recovery_new_v1(&config, &handle_);
    }
}

MediaOwner::~MediaOwner() { static_cast<void>(Close()); }

bool MediaOwner::IsOpen() const { return handle_ != nullptr; }

ScStatus MediaOwner::Apply(const ScMediaRecoveryEventV1& event,
                           ScMediaRecoveryEffectV1* effects,
                           std::size_t capacity, std::uint32_t* count) {
    if (handle_ == nullptr || effects == nullptr || count == nullptr ||
        capacity < SC_MEDIA_RECOVERY_MAX_EFFECTS) {
        return SC_INVALID_ARGUMENT;
    }
    return sc_media_recovery_apply_v1(handle_, &event, effects,
                                      static_cast<std::uint32_t>(capacity), count);
}

ScMediaRecoverySnapshotV1 MediaOwner::Snapshot() const {
    ScMediaRecoverySnapshotV1 snapshot{};
    snapshot.struct_size = sizeof(snapshot);
    snapshot.api_version = SC_API_VERSION_V1;
    if (handle_ == nullptr || sc_media_recovery_snapshot_v1(handle_, &snapshot) != SC_OK) {
        return {};
    }
    return snapshot;
}

ScStatus MediaOwner::Close() {
    ScMediaRecoveryV1* handle = handle_;
    handle_ = nullptr;
    return handle == nullptr ? SC_OK : sc_media_recovery_free_v1(handle);
}

} // namespace superconnect::source_recovery

extern "C" std::uint32_t sc_harmony_media_recovery_active_marker_v1(void) {
    return superconnect::source_recovery::RuntimeAvailable() ? SC_API_VERSION_V1 : 0;
}
