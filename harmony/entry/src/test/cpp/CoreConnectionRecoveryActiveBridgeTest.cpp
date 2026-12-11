#include "CoreConnectionRecoveryActiveBridge.h"

#include <cassert>

int main() {
    ScConnectionRecoveryConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.retry_delay_count = 1;
    config.recovery_window_ms = 1000;
    config.first_request_id = 1;
    config.retry_delays_ms[0] = 1;

    assert(sc_harmony_connection_recovery_active_marker_v1() == SC_API_VERSION_V1);
    superconnect::source_recovery::ConnectionOwner owner(config);
    assert(owner.IsOpen());

    ScConnectionRecoveryEventV1 start{};
    start.struct_size = sizeof(start);
    start.api_version = SC_API_VERSION_V1;
    start.type = SC_CONNECTION_EVENT_START;
    ScConnectionRecoveryEffectV1 effects[SC_CONNECTION_MAX_EFFECTS]{};
    std::uint32_t count = 0;
    assert(owner.Apply(start, effects, SC_CONNECTION_MAX_EFFECTS, &count) == SC_OK);
    assert(count == 4);
    const ScConnectionRecoverySnapshotV1 snapshot = owner.Snapshot();
    assert(snapshot.phase == SC_CONNECTION_PHASE_RECOVERING);
    assert(snapshot.recovery_timer_token != 0);
    assert(snapshot.discovery_generation != 0);

    assert(owner.Close() == SC_OK);
    assert(!owner.IsOpen());
    assert(owner.Close() == SC_OK);
    return 0;
}
