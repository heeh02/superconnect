#pragma once

#include "core/source_session.hpp"

#include <chrono>
#include <cstdint>

namespace superconnect {

// Each stage consumes its own budget once. Incoming bytes never refresh it.
struct WindowsSourceHandshakeDeadline final {
    using Clock = std::chrono::steady_clock;
    static constexpr auto networkTimeout = std::chrono::seconds(10);
    // Android can ask a user for first-pairing consent before sending HELLO_ACK.
    static constexpr auto approvalTimeout = std::chrono::seconds(75);

    std::uint64_t token;
    Clock::time_point deadline;
    SourceHandshakeStage stage = SourceHandshakeStage::dialing;

    explicit WindowsSourceHandshakeDeadline(std::uint64_t value, Clock::time_point now)
        : token(value), deadline(now + networkTimeout) {}

    [[nodiscard]] bool advance(std::uint64_t value, SourceHandshakeStage next, Clock::time_point now) {
        if (value == 0 || value != token || now >= deadline) return false;
        if (stage == SourceHandshakeStage::dialing && next == SourceHandshakeStage::awaitingPeer) {
            deadline = now + approvalTimeout;
        } else if (stage == SourceHandshakeStage::awaitingPeer
                   && next == SourceHandshakeStage::authenticating) {
            deadline = now + networkTimeout;
        } else {
            return false;
        }
        stage = next;
        return true;
    }
};

}  // namespace superconnect
