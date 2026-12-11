#include "AndroidListenerLifecycleBridge.h"

#include <array>
#include <cstdint>

namespace listener = superconnect::android_listener;

namespace {

bool ApplyOk(listener::Handle* handle, const listener::Event& event, listener::Effects* effects) {
    return listener::Apply(handle, event, effects) == SC_OK;
}

}  // namespace

int main() {
    constexpr std::array<std::uint64_t, 4> delays{1000, 2000, 5000, 10000};
    listener::Handle* handle = nullptr;
    if (listener::New(delays.data(), delays.size(), &handle) != SC_OK || handle == nullptr) return 1;

    listener::Effects effects{};
    if (!ApplyOk(handle, {SC_LISTENER_EVENT_APP_STARTED}, &effects) || effects.written != 4 ||
        effects.values[1].type != SC_LISTENER_EFFECT_START_LISTENER ||
        effects.values[1].route != SC_LISTENER_ROUTE_WIRED) {
        return 2;
    }
    const auto first_wired_attempt = effects.values[1].attempt_id;
    if (!ApplyOk(handle, {SC_LISTENER_EVENT_BIND_FAILED, SC_LISTENER_ROUTE_WIRED, 0,
                        first_wired_attempt, 0}, &effects) ||
        effects.written != 2 || effects.values[0].type != SC_LISTENER_EFFECT_ARM_TIMER ||
        effects.values[0].delay_ms != delays[0]) {
        return 3;
    }
    const auto retry_token = effects.values[0].timer_token;

    if (!ApplyOk(handle, {SC_LISTENER_EVENT_WIRELESS_ENDPOINT_AVAILABLE,
                        SC_LISTENER_ROUTE_WIRELESS, 10}, &effects) ||
        effects.written != 2 || effects.values[0].type != SC_LISTENER_EFFECT_START_LISTENER ||
        effects.values[0].endpoint_generation != 10) {
        return 4;
    }
    const auto first_lan_attempt = effects.values[0].attempt_id;
    if (!ApplyOk(handle, {SC_LISTENER_EVENT_BIND_SUCCEEDED, SC_LISTENER_ROUTE_WIRELESS, 0,
                        first_lan_attempt}, &effects) || effects.written != 1 ||
        effects.values[0].status != SC_LISTENER_STATUS_LISTENING) {
        return 5;
    }
    if (!ApplyOk(handle, {SC_LISTENER_EVENT_WIRELESS_ENDPOINT_CHANGED,
                        SC_LISTENER_ROUTE_WIRELESS, 11}, &effects) ||
        effects.written != 3 || effects.values[0].type != SC_LISTENER_EFFECT_STOP_LISTENER ||
        effects.values[1].type != SC_LISTENER_EFFECT_START_LISTENER ||
        effects.values[1].endpoint_generation != 11) {
        return 6;
    }
    const auto second_lan_attempt = effects.values[1].attempt_id;
    if (!ApplyOk(handle, {SC_LISTENER_EVENT_BIND_SUCCEEDED, SC_LISTENER_ROUTE_WIRELESS, 0,
                        first_lan_attempt}, &effects) || effects.written != 0) {
        return 7;
    }
    if (!ApplyOk(handle, {SC_LISTENER_EVENT_TIMER_FIRED, SC_LISTENER_ROUTE_WIRED, 0, 0,
                        retry_token + 100}, &effects) || effects.written != 0) {
        return 8;
    }
    if (!ApplyOk(handle, {SC_LISTENER_EVENT_WIRELESS_ENDPOINT_UNAVAILABLE,
                        SC_LISTENER_ROUTE_WIRELESS, 12}, &effects) ||
        effects.written != 2 || effects.values[0].attempt_id != second_lan_attempt ||
        effects.values[0].type != SC_LISTENER_EFFECT_STOP_LISTENER) {
        return 9;
    }
    if (!ApplyOk(handle, {SC_LISTENER_EVENT_APP_STOPPED}, &effects) || effects.written != 4 ||
        effects.values[1].type != SC_LISTENER_EFFECT_CANCEL_TIMER ||
        effects.values[1].timer_token != retry_token) {
        return 10;
    }

    ScListenerLifecycleSnapshotV1 snapshot{};
    if (listener::Snapshot(handle, &snapshot) != SC_OK || snapshot.running != 0 ||
        snapshot.wireless_endpoint_generation != 0 ||
        snapshot.wired_phase != SC_LISTENER_PHASE_STOPPED ||
        snapshot.wireless_phase != SC_LISTENER_PHASE_STOPPED) {
        return 11;
    }
    return listener::Free(handle) == SC_OK ? 0 : 12;
}
