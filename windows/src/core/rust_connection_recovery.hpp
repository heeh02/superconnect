#pragma once

#include "superconnect_connection_recovery.h"

#include <array>
#include <cstddef>
#include <cstdint>

namespace superconnect {

struct RustConnectionRecoveryEffect final {
    std::uint32_t type = 0;
    std::uint32_t value = 0;
    std::uint64_t generation = 0;
    std::uint64_t endpoint = 0;
    std::uint64_t attempt = 0;
    std::uint64_t timer = 0;
    std::uint64_t session = 0;
    std::uint64_t delayMs = 0;
};

struct RustConnectionRecoveryEffects final {
    std::array<RustConnectionRecoveryEffect, SC_CONNECTION_MAX_EFFECTS> values{};
    std::size_t count = 0;
};

/// Serial RAII adapter for the canonical recovery reducer. It owns no endpoint, timer or thread.
class RustConnectionRecovery final {
public:
    explicit RustConnectionRecovery(
        std::uint64_t firstRequestId = 1,
        std::uint64_t recoveryWindowMs = 120'000
    ) noexcept;
    ~RustConnectionRecovery();

    RustConnectionRecovery(const RustConnectionRecovery&) = delete;
    RustConnectionRecovery& operator=(const RustConnectionRecovery&) = delete;

    [[nodiscard]] bool available() const noexcept;
    [[nodiscard]] ScStatus start(RustConnectionRecoveryEffects& output) noexcept;
    [[nodiscard]] ScStatus path_changed(
        std::uint64_t generation,
        bool available,
        bool defaultRouteReady,
        RustConnectionRecoveryEffects& output
    ) noexcept;
    [[nodiscard]] ScStatus endpoint_observed(
        std::uint64_t discoveryGeneration,
        std::uint64_t endpoint,
        RustConnectionRecoveryEffects& output
    ) noexcept;
    [[nodiscard]] ScStatus dial_started(
        std::uint64_t attempt,
        RustConnectionRecoveryEffects& output
    ) noexcept;
    [[nodiscard]] ScStatus dial_succeeded(
        std::uint64_t attempt,
        RustConnectionRecoveryEffects& output
    ) noexcept;
    [[nodiscard]] ScStatus dial_failed(
        std::uint64_t attempt,
        std::uint32_t failure,
        RustConnectionRecoveryEffects& output
    ) noexcept;
    [[nodiscard]] ScStatus timer_fired(
        std::uint64_t token,
        RustConnectionRecoveryEffects& output
    ) noexcept;
    [[nodiscard]] ScStatus connection_lost(
        std::uint64_t session,
        std::uint32_t failure,
        RustConnectionRecoveryEffects& output
    ) noexcept;
    [[nodiscard]] ScStatus user_disconnected(
        RustConnectionRecoveryEffects& output
    ) noexcept;
    [[nodiscard]] ScStatus snapshot(ScConnectionRecoverySnapshotV1& output) const noexcept;
    void close() noexcept;

private:
    [[nodiscard]] ScStatus apply(
        std::uint32_t type,
        std::uint32_t value,
        std::uint64_t generation,
        std::uint64_t endpoint,
        std::uint64_t attempt,
        std::uint64_t timer,
        std::uint64_t session,
        RustConnectionRecoveryEffects& output
    ) noexcept;

    ScConnectionRecoveryV1* handle_ = nullptr;
};

}  // namespace superconnect
