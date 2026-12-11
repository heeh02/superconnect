#include "CoreMediaRecoveryActiveBridge.h"

#include <cassert>

int main() {
    assert(sc_harmony_media_recovery_active_marker_v1() == SC_API_VERSION_V1);
    ScMediaRecoveryConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.barrier = SC_MEDIA_RECOVERY_BARRIER_RECEIVER_OUTPUT;
    config.max_attempts = 3;
    config.stream_generation = 9;
    config.first_recovery_id = 1;
    config.first_timer_id = 1;
    superconnect::source_recovery::MediaOwner owner(config);
    assert(owner.IsOpen());

    ScMediaRecoveryEventV1 loss{};
    loss.struct_size = sizeof(loss);
    loss.api_version = SC_API_VERSION_V1;
    loss.type = SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED;
    loss.generation = config.stream_generation;
    ScMediaRecoveryEffectV1 effects[SC_MEDIA_RECOVERY_MAX_EFFECTS]{};
    std::uint32_t count = 0;
    assert(owner.Apply(loss, effects, SC_MEDIA_RECOVERY_MAX_EFFECTS, &count) == SC_OK);
    assert(count == 3);
    assert(effects[0].type == SC_MEDIA_RECOVERY_EFFECT_PAUSE_AUXILIARY);
    assert(owner.Close() == SC_OK);
    assert(!owner.IsOpen());
    assert(owner.Close() == SC_OK);
    return 0;
}
