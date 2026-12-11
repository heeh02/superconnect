#pragma once

#include "superconnect_listener_lifecycle.h"

#include <array>
#include <cstddef>
#include <cstdint>
#include <span>

#if defined(_WIN32)
#define SC_WINDOWS_LISTENER_EXPORT __declspec(dllexport)
#else
#define SC_WINDOWS_LISTENER_EXPORT
#endif

extern "C" SC_WINDOWS_LISTENER_EXPORT std::uint32_t
sc_windows_listener_lifecycle_active_marker_v1(void);

namespace superconnect {

struct RustListenerLifecycleEvent {
    std::uint32_t type = 0;
    std::uint32_t route = SC_LISTENER_ROUTE_NONE;
    std::uint64_t endpointGeneration = 0;
    std::uint64_t attemptId = 0;
    std::uint64_t timerToken = 0;
};

struct RustListenerLifecycleEffectBatch {
    std::array<ScListenerLifecycleEffectV1, SC_LISTENER_MAX_EFFECTS> values{};
    std::size_t count = 0;
};

/// Typed pull adapter over ScListenerLifecycle. It owns no thread or native
/// listener; one platform driver must call it serially.
class RustListenerLifecycle final {
public:
    RustListenerLifecycle(
        bool wiredEnabled,
        std::span<const std::uint64_t> retryDelaysMs,
        std::uint64_t firstOperationId = 1
    ) noexcept;
    ~RustListenerLifecycle();

    RustListenerLifecycle(const RustListenerLifecycle&) = delete;
    RustListenerLifecycle& operator=(const RustListenerLifecycle&) = delete;

    [[nodiscard]] bool available() const noexcept;
    [[nodiscard]] ScStatus apply(
        const RustListenerLifecycleEvent& event,
        RustListenerLifecycleEffectBatch& output
    ) noexcept;
    [[nodiscard]] ScStatus snapshot(ScListenerLifecycleSnapshotV1& output) const noexcept;
    void close() noexcept;

private:
    ScListenerLifecycleV1* handle_ = nullptr;
};

}  // namespace superconnect
