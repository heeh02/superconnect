#include "core/receiver_session_handshake_timer.hpp"

namespace superconnect {

ReceiverSessionHandshakeTimer::ReceiverSessionHandshakeTimer(
    std::chrono::milliseconds timeout
) noexcept : timeout_(timeout) {}

bool ReceiverSessionHandshakeTimer::arm(
    ReceiverSessionTimerContext context,
    Clock::time_point now
) noexcept {
    if (closed_ || active_ || context.generation == 0 || context.token == 0
        || timeout_ <= std::chrono::milliseconds::zero()) {
        return false;
    }
    active_ = ActiveTimer{context, now + timeout_};
    return true;
}

bool ReceiverSessionHandshakeTimer::extend_to_deadline(
    ReceiverSessionTimerContext context,
    Clock::time_point deadline,
    Clock::time_point now
) noexcept {
    if (closed_ || !active_ || active_->context != context
        || now >= active_->deadline || deadline <= active_->deadline || deadline <= now) {
        return false;
    }
    active_->deadline = deadline;
    return true;
}

void ReceiverSessionHandshakeTimer::cancel(ReceiverSessionTimerContext context) noexcept {
    if (active_ && active_->context == context) active_.reset();
}

void ReceiverSessionHandshakeTimer::close() noexcept {
    if (closed_) return;
    closed_ = true;
    active_.reset();
}

std::optional<ReceiverSessionTimerContext> ReceiverSessionHandshakeTimer::take_expired(
    Clock::time_point now
) noexcept {
    if (closed_ || !active_ || now < active_->deadline) return std::nullopt;
    const auto context = active_->context;
    active_.reset();
    return context;
}

}  // namespace superconnect
