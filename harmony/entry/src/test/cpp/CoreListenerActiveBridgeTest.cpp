#include "CoreListenerActiveBridge.h"

#include <array>
#include <cassert>
#include <cstdint>
#include <iostream>

namespace {

using superconnect::listener::ListenerOwner;

ScListenerLifecycleEventV1 Event(std::uint32_t type, std::uint32_t route = 0,
                                 std::uint64_t endpoint = 0,
                                 std::uint64_t attempt = 0,
                                 std::uint64_t timer = 0) {
    ScListenerLifecycleEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = type;
    event.route = route;
    event.endpoint_generation = endpoint;
    event.attempt_id = attempt;
    event.timer_token = timer;
    return event;
}

struct Batch {
    std::array<ScListenerLifecycleEffectV1, SC_LISTENER_MAX_EFFECTS> values{};
    std::uint32_t count = 0;
};

Batch Apply(ListenerOwner& owner, const ScListenerLifecycleEventV1& event) {
    Batch batch;
    assert(owner.Apply(event, batch.values.data(), batch.values.size(), &batch.count) == SC_OK);
    assert(batch.count <= batch.values.size());
    return batch;
}

const ScListenerLifecycleEffectV1* Find(const Batch& batch, std::uint32_t type,
                                        std::uint32_t route) {
    for (std::uint32_t index = 0; index < batch.count; ++index) {
        if (batch.values[index].type == type && batch.values[index].route == route) {
            return &batch.values[index];
        }
    }
    return nullptr;
}

} // namespace

int main() {
    assert(sc_harmony_listener_active_marker_v1() == SC_API_VERSION_V1);
    ScListenerLifecycleConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.wired_enabled = 1;
    config.retry_delay_count = 4;
    config.first_operation_id = 1;
    config.retry_delays_ms[0] = 1000;
    config.retry_delays_ms[1] = 2000;
    config.retry_delays_ms[2] = 5000;
    config.retry_delays_ms[3] = 10000;
    ListenerOwner owner(config);
    assert(owner.IsOpen());

    const auto started = Apply(owner, Event(SC_LISTENER_EVENT_APP_STARTED));
    const auto* wired = Find(started, SC_LISTENER_EFFECT_START_LISTENER,
                             SC_LISTENER_ROUTE_WIRED);
    assert(wired != nullptr && wired->attempt_id != 0 && wired->endpoint_generation == 0);

    const auto failed = Apply(owner, Event(SC_LISTENER_EVENT_BIND_FAILED,
                                            SC_LISTENER_ROUTE_WIRED, 0,
                                            wired->attempt_id));
    const auto* timer = Find(failed, SC_LISTENER_EFFECT_ARM_TIMER,
                             SC_LISTENER_ROUTE_WIRED);
    assert(timer != nullptr && timer->timer_token != 0 && timer->delay_ms == 1000);
    assert(Apply(owner, Event(SC_LISTENER_EVENT_TIMER_FIRED,
                              SC_LISTENER_ROUTE_WIRED, 0, 0,
                              timer->timer_token + 1)).count == 0);
    const auto retried = Apply(owner, Event(SC_LISTENER_EVENT_TIMER_FIRED,
                                            SC_LISTENER_ROUTE_WIRED, 0, 0,
                                            timer->timer_token));
    const auto* wiredRetry = Find(retried, SC_LISTENER_EFFECT_START_LISTENER,
                                  SC_LISTENER_ROUTE_WIRED);
    assert(wiredRetry != nullptr && wiredRetry->attempt_id != wired->attempt_id);

    const auto available = Apply(owner, Event(SC_LISTENER_EVENT_WIRELESS_ENDPOINT_AVAILABLE,
                                               SC_LISTENER_ROUTE_WIRELESS, 10));
    const auto* firstLan = Find(available, SC_LISTENER_EFFECT_START_LISTENER,
                                SC_LISTENER_ROUTE_WIRELESS);
    assert(firstLan != nullptr && firstLan->endpoint_generation == 10);
    const std::uint64_t firstLanAttempt = firstLan->attempt_id;
    const auto bound = Apply(owner, Event(SC_LISTENER_EVENT_BIND_SUCCEEDED,
                                          SC_LISTENER_ROUTE_WIRELESS, 0,
                                          firstLanAttempt));
    const auto* listening = Find(bound, SC_LISTENER_EFFECT_STATUS,
                                 SC_LISTENER_ROUTE_WIRELESS);
    assert(listening != nullptr && listening->status == SC_LISTENER_STATUS_LISTENING);

    const auto changed = Apply(owner, Event(SC_LISTENER_EVENT_WIRELESS_ENDPOINT_CHANGED,
                                             SC_LISTENER_ROUTE_WIRELESS, 11));
    const auto* stopped = Find(changed, SC_LISTENER_EFFECT_STOP_LISTENER,
                               SC_LISTENER_ROUTE_WIRELESS);
    const auto* secondLan = Find(changed, SC_LISTENER_EFFECT_START_LISTENER,
                                 SC_LISTENER_ROUTE_WIRELESS);
    assert(stopped != nullptr && stopped->attempt_id == firstLanAttempt);
    assert(secondLan != nullptr && secondLan->endpoint_generation == 11 &&
           secondLan->attempt_id != firstLanAttempt);
    assert(Apply(owner, Event(SC_LISTENER_EVENT_BIND_SUCCEEDED,
                              SC_LISTENER_ROUTE_WIRELESS, 0,
                              firstLanAttempt)).count == 0);

    const auto unavailable = Apply(owner, Event(SC_LISTENER_EVENT_WIRELESS_ENDPOINT_UNAVAILABLE,
                                                 SC_LISTENER_ROUTE_WIRELESS, 12));
    const auto* stoppedSecond = Find(unavailable, SC_LISTENER_EFFECT_STOP_LISTENER,
                                     SC_LISTENER_ROUTE_WIRELESS);
    assert(stoppedSecond != nullptr && stoppedSecond->attempt_id == secondLan->attempt_id);
    assert(Apply(owner, Event(SC_LISTENER_EVENT_BIND_FAILED,
                              SC_LISTENER_ROUTE_WIRELESS, 0,
                              secondLan->attempt_id)).count == 0);

    const auto stoppedApp = Apply(owner, Event(SC_LISTENER_EVENT_APP_STOPPED));
    assert(Find(stoppedApp, SC_LISTENER_EFFECT_STOP_LISTENER,
                SC_LISTENER_ROUTE_WIRED) != nullptr);
    const auto snapshot = owner.Snapshot();
    assert(snapshot.running == 0 && snapshot.wireless_endpoint_generation == 0 &&
           snapshot.wired_phase == SC_LISTENER_PHASE_STOPPED &&
           snapshot.wireless_phase == SC_LISTENER_PHASE_STOPPED);
    assert(owner.Close() == SC_OK);
    std::cout << "PASS: Harmony active Rust listener lifecycle bridge\n";
}
