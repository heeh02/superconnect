#include "core/receiver_session.hpp"
#include "superconnect_control_envelope.h"

#include <array>
#include <utility>

namespace superconnect {
namespace {

std::optional<std::string> error_control(std::uint32_t reason) {
    std::size_t needed = 0;
    if (sc_control_error_wire_encode_v1(reason, nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL
        || needed == 0 || needed > 512) return std::nullopt;
    std::array<std::uint8_t, 512> output{};
    const auto capacity = needed;
    if (sc_control_error_wire_encode_v1(reason, output.data(), capacity, &needed) != SC_OK
        || needed != capacity) return std::nullopt;
    return std::string(reinterpret_cast<const char*>(output.data()), needed);
}

std::optional<std::string> session_fatal_error_control(std::uint32_t reason) {
    std::size_t needed = 0;
    if (sc_control_session_fatal_error_wire_encode_v1(
            reason, nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL
        || needed == 0 || needed > 512) return std::nullopt;
    std::array<std::uint8_t, 512> output{};
    const auto capacity = needed;
    if (sc_control_session_fatal_error_wire_encode_v1(
            reason, output.data(), capacity, &needed) != SC_OK
        || needed != capacity) return std::nullopt;
    return std::string(reinterpret_cast<const char*>(output.data()), needed);
}

}  // namespace

void ReceiverSession::fail_transport(std::string reason, std::uint32_t controlErrorReason) {
    if (state() == ReceiverSessionState::failed || state() == ReceiverSessionState::closed) return;
    wireFailureOverride_ = std::move(reason);
    wireFailureReason_ = controlErrorReason;
#ifdef SUPERCONNECT_HAS_RUST_SESSION
    apply_event(SC_SESSION_EVENT_TRANSPORT_FAILED);
#else
    notify_fatal(0);
#endif
}

void ReceiverSession::notify_fatal(std::uint32_t reason) {
    if (state() == ReceiverSessionState::failed || state() == ReceiverSessionState::closed) return;
    const auto message = wireFailureOverride_.empty()
        ? "session fatal reason=" + std::to_string(reason) : wireFailureOverride_;
    if (callbacks_.onLog) callbacks_.onLog(message);
    const auto wire = wireFailureOverride_.empty()
        ? session_fatal_error_control(reason) : error_control(wireFailureReason_);
    if (wire) {
        static_cast<void>(send_control(*wire));
    }
    if (authenticator_) authenticator_->reset();
#ifdef SUPERCONNECT_HAS_RUST_RECEIVER_PROGRESS
    if (receiverProgressFeedback_) receiverProgressFeedback_->disconnect(generation_);
#endif
    clear_artifacts();
    transition(ReceiverSessionState::failed);
}

}  // namespace superconnect
