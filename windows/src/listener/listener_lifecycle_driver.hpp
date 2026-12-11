#pragma once

#include "core/rust_listener_lifecycle.hpp"

#include <cstdint>
#include <deque>
#include <functional>
#include <span>

namespace superconnect {

enum class ListenerRoute : std::uint32_t {
    wired = SC_LISTENER_ROUTE_WIRED,
    wireless = SC_LISTENER_ROUTE_WIRELESS,
};

struct ListenerLifecycleDriverCallbacks {
    std::function<void(ListenerRoute, std::uint64_t endpoint, std::uint64_t attempt)> startListener;
    std::function<void(ListenerRoute, std::uint64_t attempt)> stopListener;
    std::function<void(ListenerRoute, std::uint64_t token, std::uint64_t delayMs)> armTimer;
    std::function<void(ListenerRoute, std::uint64_t token)> cancelTimer;
    std::function<void(const ScListenerLifecycleEffectV1&)> status;
    std::function<void()> fatal;
};

/// Serial effect executor. Rust owns route desire, bind identities, retry
/// backoff and timer identities; callbacks only perform platform effects.
class ListenerLifecycleDriver final {
public:
    ListenerLifecycleDriver(
        ListenerLifecycleDriverCallbacks callbacks,
        bool wiredEnabled,
        std::span<const std::uint64_t> retryDelaysMs,
        std::uint64_t firstOperationId = 1
    ) noexcept;

    ListenerLifecycleDriver(const ListenerLifecycleDriver&) = delete;
    ListenerLifecycleDriver& operator=(const ListenerLifecycleDriver&) = delete;

    [[nodiscard]] bool available() const noexcept;
    void start();
    void stop();
    void wireless_endpoint_available(std::uint64_t generation);
    void wireless_endpoint_changed(std::uint64_t generation);
    void wireless_endpoint_unavailable(std::uint64_t generation);
    void bind_succeeded(ListenerRoute route, std::uint64_t attempt);
    void bind_failed(ListenerRoute route, std::uint64_t attempt);
    void timer_fired(ListenerRoute route, std::uint64_t token);
    [[nodiscard]] ScStatus snapshot(ScListenerLifecycleSnapshotV1& output) const noexcept;

private:
    void submit(RustListenerLifecycleEvent event);
    void drain();
    void execute(const RustListenerLifecycleEffectBatch& effects);
    void fail_closed();
    static bool route(std::uint32_t value, ListenerRoute& output) noexcept;

    RustListenerLifecycle core_;
    ListenerLifecycleDriverCallbacks callbacks_;
    std::deque<RustListenerLifecycleEvent> pending_;
    bool dispatching_ = false;
    bool failedClosed_ = false;
};

}  // namespace superconnect
