#include "listener/listener_lifecycle_driver.hpp"

#include <utility>

namespace superconnect {

ListenerLifecycleDriver::ListenerLifecycleDriver(
    ListenerLifecycleDriverCallbacks callbacks,
    bool wiredEnabled,
    std::span<const std::uint64_t> retryDelaysMs,
    std::uint64_t firstOperationId
) noexcept : core_(wiredEnabled, retryDelaysMs, firstOperationId),
    callbacks_(std::move(callbacks)) {}

bool ListenerLifecycleDriver::available() const noexcept {
    return core_.available() && sc_windows_listener_lifecycle_active_marker_v1() == 1;
}

void ListenerLifecycleDriver::start() {
    submit({.type = SC_LISTENER_EVENT_APP_STARTED});
}

void ListenerLifecycleDriver::stop() {
    submit({.type = SC_LISTENER_EVENT_APP_STOPPED});
}

void ListenerLifecycleDriver::wireless_endpoint_available(std::uint64_t generation) {
    submit({
        .type = SC_LISTENER_EVENT_WIRELESS_ENDPOINT_AVAILABLE,
        .route = SC_LISTENER_ROUTE_WIRELESS,
        .endpointGeneration = generation,
    });
}

void ListenerLifecycleDriver::wireless_endpoint_changed(std::uint64_t generation) {
    submit({
        .type = SC_LISTENER_EVENT_WIRELESS_ENDPOINT_CHANGED,
        .route = SC_LISTENER_ROUTE_WIRELESS,
        .endpointGeneration = generation,
    });
}

void ListenerLifecycleDriver::wireless_endpoint_unavailable(std::uint64_t generation) {
    submit({
        .type = SC_LISTENER_EVENT_WIRELESS_ENDPOINT_UNAVAILABLE,
        .route = SC_LISTENER_ROUTE_WIRELESS,
        .endpointGeneration = generation,
    });
}

void ListenerLifecycleDriver::bind_succeeded(ListenerRoute routeValue, std::uint64_t attempt) {
    submit({
        .type = SC_LISTENER_EVENT_BIND_SUCCEEDED,
        .route = static_cast<std::uint32_t>(routeValue),
        .attemptId = attempt,
    });
}

void ListenerLifecycleDriver::bind_failed(ListenerRoute routeValue, std::uint64_t attempt) {
    submit({
        .type = SC_LISTENER_EVENT_BIND_FAILED,
        .route = static_cast<std::uint32_t>(routeValue),
        .attemptId = attempt,
    });
}

void ListenerLifecycleDriver::timer_fired(ListenerRoute routeValue, std::uint64_t token) {
    submit({
        .type = SC_LISTENER_EVENT_TIMER_FIRED,
        .route = static_cast<std::uint32_t>(routeValue),
        .timerToken = token,
    });
}

ScStatus ListenerLifecycleDriver::snapshot(ScListenerLifecycleSnapshotV1& output) const noexcept {
    return core_.snapshot(output);
}

void ListenerLifecycleDriver::submit(RustListenerLifecycleEvent event) {
    if (!available() || failedClosed_) return;
    pending_.push_back(event);
    if (!dispatching_) drain();
}

void ListenerLifecycleDriver::drain() {
    dispatching_ = true;
    while (!pending_.empty() && !failedClosed_) {
        const auto current = pending_.front();
        pending_.pop_front();
        RustListenerLifecycleEffectBatch effects;
        if (core_.apply(current, effects) != SC_OK) {
            fail_closed();
            break;
        }
        execute(effects);
    }
    dispatching_ = false;
}

void ListenerLifecycleDriver::execute(const RustListenerLifecycleEffectBatch& effects) {
    for (std::size_t index = 0; index < effects.count; ++index) {
        const auto& effect = effects.values[index];
        ListenerRoute effectRoute{};
        switch (effect.type) {
        case SC_LISTENER_EFFECT_START_LISTENER:
            if (!route(effect.route, effectRoute) || !callbacks_.startListener) {
                fail_closed();
                return;
            }
            callbacks_.startListener(effectRoute, effect.endpoint_generation, effect.attempt_id);
            break;
        case SC_LISTENER_EFFECT_STOP_LISTENER:
            if (!route(effect.route, effectRoute) || !callbacks_.stopListener) {
                fail_closed();
                return;
            }
            callbacks_.stopListener(effectRoute, effect.attempt_id);
            break;
        case SC_LISTENER_EFFECT_ARM_TIMER:
            if (!route(effect.route, effectRoute) || !callbacks_.armTimer) {
                fail_closed();
                return;
            }
            callbacks_.armTimer(effectRoute, effect.timer_token, effect.delay_ms);
            break;
        case SC_LISTENER_EFFECT_CANCEL_TIMER:
            if (!route(effect.route, effectRoute) || !callbacks_.cancelTimer) {
                fail_closed();
                return;
            }
            callbacks_.cancelTimer(effectRoute, effect.timer_token);
            break;
        case SC_LISTENER_EFFECT_STATUS:
            if (callbacks_.status) callbacks_.status(effect);
            break;
        default:
            fail_closed();
            return;
        }
    }
}

void ListenerLifecycleDriver::fail_closed() {
    if (failedClosed_) return;
    failedClosed_ = true;
    pending_.clear();
    core_.close();
    if (callbacks_.fatal) callbacks_.fatal();
}

bool ListenerLifecycleDriver::route(std::uint32_t value, ListenerRoute& output) noexcept {
    if (value == SC_LISTENER_ROUTE_WIRED) {
        output = ListenerRoute::wired;
        return true;
    }
    if (value == SC_LISTENER_ROUTE_WIRELESS) {
        output = ListenerRoute::wireless;
        return true;
    }
    return false;
}

}  // namespace superconnect
