#include "core/receiver_session.hpp"

#include "superconnect_control_envelope.h"
#include "superconnect_input_ownership.h"

#include <algorithm>
#include <utility>

namespace superconnect {
namespace {

std::span<const std::uint8_t> bytes(std::string_view text) {
    return {reinterpret_cast<const std::uint8_t*>(text.data()), text.size()};
}

}  // namespace

bool ReceiverSession::send_input(const InputEvent& event) {
    std::scoped_lock lock(outboundMutex_);
    if (outboundClosed_ || state() != ReceiverSessionState::ready || !callbacks_.send)
        return false;
    if (capabilityBinding_ && capabilityBinding_->intentV2 && capabilityBinding_->inputPolicy
        == capability_intent_v2_wire::CapabilityIntentV2InputPolicy::view_only) return false;
    const auto encoded = encode_input(event);
    if (!encoded) return false;
    auto frame = seal_frame(Channel::input, 0, *encoded);
    return frame && callbacks_.send(std::move(*frame), is_replaceable_input(event));
}

bool ReceiverSession::send_input_reset(std::string reason) {
    return send_input_reset(reason, [this](std::vector<std::uint8_t> frame) {
        return callbacks_.send && callbacks_.send(std::move(frame), false);
    });
}

bool ReceiverSession::send_input_reset(
    std::string_view reason, const std::function<bool(std::vector<std::uint8_t>)>& admit
) {
    std::scoped_lock lock(outboundMutex_);
    if (outboundClosed_ || !admit) return false;
    auto frame = seal_input_reset(reason);
    return frame && admit(std::move(*frame));
}

std::optional<std::vector<std::uint8_t>> ReceiverSession::seal_input_reset(std::string_view reason) {
    if (state() != ReceiverSessionState::ready) return std::nullopt;
    if (reason.size() > SC_INPUT_RESET_REASON_MAX_BYTES_V1) return std::nullopt;
    ScInputResetWireV1 value{};
    value.struct_size = sizeof(value);
    value.api_version = SC_API_VERSION_V1;
    value.reason_size = static_cast<std::uint32_t>(reason.size());
    std::copy(reason.begin(), reason.end(), value.reason);
    std::size_t needed = 0;
    if (sc_input_reset_wire_encode_v1(&value, nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL ||
        needed == 0 || needed > 160) return std::nullopt;
    std::vector<std::uint8_t> output(needed);
    const auto capacity = needed;
    if (sc_input_reset_wire_encode_v1(&value, output.data(), output.size(), &needed) != SC_OK ||
        needed != capacity) return std::nullopt;
    return seal_frame(Channel::control, 0, output);
}

bool ReceiverSession::request_keyframe() {
    if (state() != ReceiverSessionState::ready) return false;
    ScKeyframeRequestWireV1 value{};
    value.struct_size = sizeof(value);
    value.api_version = SC_API_VERSION_V1;
    value.reason = SC_KEYFRAME_REQUEST_REASON_UNSPECIFIED;
    std::size_t needed = 0;
    if (sc_keyframe_request_wire_encode_v1(&value, nullptr, 0, &needed)
            != SC_BUFFER_TOO_SMALL || needed == 0 || needed > 256) return false;
    std::vector<std::uint8_t> output(needed);
    const auto expected = needed;
    if (sc_keyframe_request_wire_encode_v1(
            &value, output.data(), output.size(), &needed) != SC_OK
        || needed != expected) return false;
    return send_control({reinterpret_cast<const char*>(output.data()), output.size()}, true);
}

bool ReceiverSession::send_control(std::string_view json, bool requireReady) {
    std::scoped_lock lock(outboundMutex_);
    if (outboundClosed_ || !callbacks_.send
        || (requireReady && state() != ReceiverSessionState::ready)) return false;
    auto frame = seal_frame(Channel::control, 0, bytes(json));
    return frame && callbacks_.send(std::move(*frame), false);
}

bool ReceiverSession::send_final_ack(std::string json, std::uint64_t operation) {
    // The serial handshake owner is the only producer until this exact ACK
    // completes. No UI, recovery or progress output is admitted before Ready.
    std::optional<std::vector<std::uint8_t>> frame;
    {
        std::scoped_lock lock(outboundMutex_);
        if (outboundClosed_ || state() == ReceiverSessionState::ready
            || operation == 0 || !callbacks_.sendFinalAckAndWait) return false;
        frame = seal_frame(Channel::control, 0, bytes(json));
    }
    return frame && callbacks_.sendFinalAckAndWait(std::move(*frame), operation, generation_);
}

void ReceiverSession::finish_outbound(const std::optional<std::string>& finalControl) {
    std::optional<std::vector<std::uint8_t>> frame;
    {
        std::scoped_lock lock(outboundMutex_);
        if (outboundClosed_) return;
        outboundClosed_ = true;
        if (finalControl && callbacks_.send)
            frame = seal_frame(Channel::control, 0, bytes(*finalControl));
    }
    // BYE may wait for the writer. The fence makes this the last admission,
    // so a racing UI or decoder callback can fail promptly while we wait.
    if (frame) static_cast<void>(callbacks_.send(std::move(*frame), false));
}

std::optional<std::vector<std::uint8_t>> ReceiverSession::seal_frame(
    Channel channel,
    std::uint8_t flags,
    std::span<const std::uint8_t> payload
) {
    std::vector<std::uint8_t> output;
    if (!sessionCore_ || sessionCore_->seal_frame(
            static_cast<std::uint8_t>(channel), flags, payload, output) != SC_OK) {
        return std::nullopt;
    }
    return output;
}

}  // namespace superconnect
