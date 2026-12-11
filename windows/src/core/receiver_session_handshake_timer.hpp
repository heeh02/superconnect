#pragma once

#include <chrono>
#include <cstdint>
#include <optional>

namespace superconnect {

struct ReceiverSessionTimerContext {
    std::uint64_t generation = 0;
    std::uint64_t token = 0;

    constexpr bool operator==(const ReceiverSessionTimerContext&) const noexcept = default;
};

/// Serial, one-shot platform clock for one ReceiverSession owner. Rust supplies timer identity;
/// Windows supplies only a steady-clock deadline and returns the exact identity when it expires.
class ReceiverSessionHandshakeTimer final {
public:
    using Clock = std::chrono::steady_clock;

    explicit ReceiverSessionHandshakeTimer(
        std::chrono::milliseconds timeout = std::chrono::seconds(30)
    ) noexcept;

    [[nodiscard]] bool arm(
        ReceiverSessionTimerContext context,
        Clock::time_point now = Clock::now()
    ) noexcept;
    /// Extends only the matching active identity; generation and token remain unchanged.
    [[nodiscard]] bool extend_to_deadline(
        ReceiverSessionTimerContext context,
        Clock::time_point deadline,
        Clock::time_point now = Clock::now()
    ) noexcept;
    void cancel(ReceiverSessionTimerContext context) noexcept;
    void close() noexcept;
    [[nodiscard]] std::optional<ReceiverSessionTimerContext> take_expired(
        Clock::time_point now = Clock::now()
    ) noexcept;

private:
    struct ActiveTimer {
        ReceiverSessionTimerContext context;
        Clock::time_point deadline;
    };

    std::chrono::milliseconds timeout_;
    std::optional<ActiveTimer> active_;
    bool closed_ = false;
};

}  // namespace superconnect
