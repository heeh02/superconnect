#include "ListenerLifecycleVectors.generated.h"
#include "listener/listener_lifecycle_driver.hpp"

#include <cstdlib>
#include <array>
#include <iostream>
#include <string_view>
#include <vector>

namespace {

using superconnect::ListenerLifecycleDriver;
using superconnect::ListenerLifecycleDriverCallbacks;
using superconnect::ListenerRoute;
using superconnect::RustListenerLifecycle;
using superconnect::RustListenerLifecycleEffectBatch;
using superconnect::RustListenerLifecycleEvent;

void require(bool condition, std::string_view message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        std::exit(1);
    }
}

bool same_effect(const ScListenerLifecycleEffectV1& actual, const SharedListenerEffect& expected) {
    return actual.type == expected.type && actual.route == expected.route
        && actual.status == expected.status && actual.backoff_step == expected.backoffStep
        && actual.endpoint_generation == expected.endpoint && actual.attempt_id == expected.attempt
        && actual.timer_token == expected.timer && actual.delay_ms == expected.delayMs;
}

void shared_vectors_match_the_rust_abi() {
    for (const auto& vector : kSharedListenerCases) {
        RustListenerLifecycle lifecycle(
            vector.wiredEnabled,
            {vector.retryDelays, vector.retryDelayCount},
            vector.firstOperationId
        );
        require(lifecycle.available(), vector.name);
        std::size_t expectedIndex = 0;
        for (std::size_t index = 0; index < vector.eventCount; ++index) {
            const auto& item = vector.events[index];
            RustListenerLifecycleEffectBatch effects;
            require(lifecycle.apply({
                .type = item.type,
                .route = item.route,
                .endpointGeneration = item.endpoint,
                .attemptId = item.attempt,
                .timerToken = item.timer,
            }, effects) == SC_OK, vector.name);
            for (std::size_t effect = 0; effect < effects.count; ++effect) {
                require(expectedIndex < vector.effectCount, "vector emitted too many effects");
                require(same_effect(effects.values[effect], vector.effects[expectedIndex]), vector.name);
                ++expectedIndex;
            }
        }
        require(expectedIndex == vector.effectCount, "vector emitted too few effects");
    }
}

struct Harness {
    ListenerLifecycleDriver* driver = nullptr;
    std::vector<std::uint64_t> starts;
    std::vector<std::uint64_t> stops;
    std::vector<std::uint64_t> armed;
    std::vector<std::uint64_t> cancelled;
    std::size_t fatals = 0;
    bool failFirstBind = true;

    ListenerLifecycleDriverCallbacks callbacks() {
        return {
            .startListener = [this](ListenerRoute route, std::uint64_t, std::uint64_t attempt) {
                starts.push_back(attempt);
                if (failFirstBind) {
                    failFirstBind = false;
                    driver->bind_failed(route, attempt);
                } else {
                    driver->bind_succeeded(route, attempt);
                }
            },
            .stopListener = [this](ListenerRoute, std::uint64_t attempt) {
                stops.push_back(attempt);
            },
            .armTimer = [this](ListenerRoute, std::uint64_t token, std::uint64_t) {
                armed.push_back(token);
            },
            .cancelTimer = [this](ListenerRoute, std::uint64_t token) {
                cancelled.push_back(token);
            },
            .status = {},
            .fatal = [this] { ++fatals; },
        };
    }
};

void fixed_listener_retries_and_stops_through_rust() {
    Harness harness;
    constexpr std::array<std::uint64_t, 2> delays{10, 20};
    ListenerLifecycleDriver driver(harness.callbacks(), true, delays, 100);
    harness.driver = &driver;
    require(driver.available(), "typed listener driver is available");

    driver.start();
    require(harness.starts.size() == 1 && harness.armed.size() == 1,
            "failed first bind arms one Rust retry");
    const auto stale = harness.armed.front() + 10;
    driver.timer_fired(ListenerRoute::wired, stale);
    require(harness.starts.size() == 1, "stale timer cannot start a listener");
    driver.timer_fired(ListenerRoute::wired, harness.armed.front());
    require(harness.starts.size() == 2, "matching timer starts one retry attempt");

    ScListenerLifecycleSnapshotV1 snapshot{};
    require(driver.snapshot(snapshot) == SC_OK, "listener snapshot succeeds");
    require(snapshot.wired_phase == SC_LISTENER_PHASE_LISTENING,
            "successful retry reaches listening through Rust");
    driver.stop();
    require(harness.stops.size() == 1 && harness.stops.front() == harness.starts.back(),
            "app stop closes exactly the Rust-owned attempt");
    require(harness.fatals == 0, "valid lifecycle has no fatal effects");
}

void stop_cancels_a_pending_retry() {
    Harness harness;
    harness.failFirstBind = true;
    constexpr std::array<std::uint64_t, 2> delays{10, 20};
    ListenerLifecycleDriver driver(harness.callbacks(), true, delays, 200);
    harness.driver = &driver;
    driver.start();
    const auto pendingToken = harness.armed.front();
    driver.stop();
    require(harness.cancelled.size() == 1 && harness.cancelled.front() == pendingToken,
            "stop cancels the exact Rust-owned retry token");
    driver.timer_fired(ListenerRoute::wired, pendingToken);
    require(harness.starts.size() == 1, "late timer cannot restart a stopped app");
}

}  // namespace

int main() {
    require(sc_windows_listener_lifecycle_active_marker_v1() == 1,
            "Windows links the active typed Rust listener adapter");
    shared_vectors_match_the_rust_abi();
    fixed_listener_retries_and_stops_through_rust();
    stop_cancels_a_pending_retry();
    std::cout << "Windows active Rust listener lifecycle tests passed\n";
    return 0;
}
