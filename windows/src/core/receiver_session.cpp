#include "core/receiver_session.hpp"

#include "superconnect_control_envelope.h"
#include "superconnect_input_ownership.h"
#include "superconnect_media_recovery.h"
#include "superconnect_session.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <utility>

namespace superconnect {
namespace {

std::string utf8(std::span<const std::uint8_t> bytes) {
    return {reinterpret_cast<const char*>(bytes.data()), bytes.size()};
}

std::vector<std::uint8_t> bytes(std::string_view value) {
    return {value.begin(), value.end()};
}

std::uint64_t monotonic_micros() {
    return static_cast<std::uint64_t>(std::chrono::duration_cast<std::chrono::microseconds>(
        std::chrono::steady_clock::now().time_since_epoch()
    ).count());
}

std::optional<std::string> session_control(ScSessionControlWireV1 value) {
    value.struct_size = sizeof(value);
    value.api_version = SC_API_VERSION_V1;
    std::size_t needed = 0;
    if (sc_session_control_wire_encode_v1(&value, nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL
        || needed == 0 || needed > 160) return std::nullopt;
    std::array<std::uint8_t, 160> output{};
    const auto capacity = needed;
    if (sc_session_control_wire_encode_v1(&value, output.data(), capacity, &needed) != SC_OK
        || needed != capacity) return std::nullopt;
    return std::string(reinterpret_cast<const char*>(output.data()), needed);
}

std::optional<ScSessionControlWireV1> session_control(std::span<const std::uint8_t> input) {
    ScSessionControlWireV1 output{};
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    if (sc_session_control_wire_decode_v1(input.data(), input.size(), &output) != SC_OK) {
        return std::nullopt;
    }
    return output;
}

std::optional<ScAuthWireMessageV1> auth_control(std::span<const std::uint8_t> input) {
    ScAuthWireMessageV1 output{};
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    if (sc_auth_wire_decode_v1(input.data(), input.size(), &output) != SC_OK) {
        return std::nullopt;
    }
    return output;
}

std::optional<ScSessionHelloWireV1> hello_control(std::span<const std::uint8_t> input) {
    ScSessionHelloWireV1 output{};
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    if (sc_session_hello_wire_decode_v1(input.data(), input.size(), &output) != SC_OK) {
        return std::nullopt;
    }
    return output;
}

std::string text(const ScSessionHelloTextV1& value) {
    return {reinterpret_cast<const char*>(value.bytes), value.length};
}

std::optional<VideoConfig> video_config_control(std::span<const std::uint8_t> input) {
    ScVideoConfigWireV1 output{};
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    if (sc_video_config_wire_decode_v1(input.data(), input.size(), &output) != SC_OK
        || output.codec != SC_VIDEO_CODEC_H264_V1 || output.hdr != SC_VIDEO_HDR_OFF_V1
        || output.low_latency > 1) return std::nullopt;
    return VideoConfig{static_cast<int>(output.width), static_cast<int>(output.height),
                       static_cast<int>(output.refresh_rate), "h264", "off",
                       output.low_latency == 1};
}

}  // namespace

ReceiverSession::ReceiverSession(
    std::string peerId,
    std::string deviceName,
    ReceiverCaps caps,
    bool loopbackPeer,
    std::uint64_t generation,
    std::uint64_t authorizedCapabilities,
    capability_intent_profile_v2_wire::CapabilityIntentProfileV2Axes
        capabilityIntentProductProfile,
    ReceiverSessionCallbacks callbacks,
    std::shared_ptr<ReceiverAuthenticator> authenticator
) : peerId_(std::move(peerId)),
    deviceName_(std::move(deviceName)),
    caps_(caps),
    loopbackPeer_(loopbackPeer),
    generation_(generation),
    authorizedCapabilities_(authorizedCapabilities),
    capabilityIntentProductProfile_(capabilityIntentProductProfile),
    callbacks_(std::move(callbacks)),
    authenticator_(std::move(authenticator)) {
#ifdef SUPERCONNECT_HAS_RUST_SESSION
    const auto origin = loopbackPeer_
        ? SC_SESSION_ORIGIN_TRUSTED_LOCAL
        : SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED;
    sessionCore_ = std::make_unique<RustSecureConnection>(
        generation_, 2, 1, origin,
        std::span(reinterpret_cast<const std::uint8_t*>(peerId_.data()), peerId_.size())
    );
    if (!sessionCore_->available() || sc_windows_secure_connection_active_marker_v1() != 1
#ifdef SUPERCONNECT_HAS_RUST_CAPABILITY
        || sc_windows_capability_active_marker_v1() != 1
        || sc_windows_capability_intent_v2_active_marker_v2()
            != SC_CAPABILITY_INTENT_API_VERSION_V2
#endif
    ) {
        if (callbacks_.onLog) callbacks_.onLog("Rust session/capability core unavailable");
        transition(ReceiverSessionState::failed);
        return;
    }
#ifdef SUPERCONNECT_HAS_RUST_RECEIVER_PROGRESS
    receiverProgressFeedback_ = std::make_unique<ReceiverProgressFeedbackPublisher>(
        ReceiverProgressFeedbackCallbacks{
            .sendReliableControl = [this](std::string json) {
                if (state() != ReceiverSessionState::ready
                    || !callbacks_.sendReceiverProgress) {
                    return false;
                }
                const auto frame = seal_frame(Channel::control, 0, bytes(json));
                return frame && callbacks_.sendReceiverProgress(*frame);
            },
        }
    );
#endif
    apply_event(SC_SESSION_EVENT_START);
#else
    if (callbacks_.onLog) callbacks_.onLog("Rust session core unavailable");
    transition(ReceiverSessionState::failed);
#endif
}

ReceiverSession::~ReceiverSession() {
    cancel_active_handshake_timer();
#ifdef SUPERCONNECT_HAS_RUST_RECEIVER_PROGRESS
    if (receiverProgressFeedback_) receiverProgressFeedback_->disconnect(generation_);
#endif
    if (authenticator_) authenticator_->reset();
}

bool ReceiverSession::records_active() const noexcept {
    ScSecureConnectionSnapshotV1 snapshot{};
    return sessionCore_ && sessionCore_->snapshot(snapshot) == SC_OK
        && snapshot.records_active == 1 && snapshot.invariants_hold == 1;
}

bool ReceiverSession::send_input(const InputEvent& event) {
    if (state() != ReceiverSessionState::ready || !callbacks_.send) return false;
    if (capabilityBinding_ && capabilityBinding_->intentV2 && capabilityBinding_->inputPolicy
        == capability_intent_v2_wire::CapabilityIntentV2InputPolicy::view_only) return false;
    const auto encoded = encode_input(event);
    if (!encoded) return false;
    const auto frame = seal_frame(Channel::input, 0, *encoded);
    return frame && callbacks_.send(*frame, is_replaceable_input(event));
}

bool ReceiverSession::send_input_reset(std::string reason) {
    const auto frame = seal_input_reset(reason);
    return frame && callbacks_.send && callbacks_.send(*frame, false);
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
    return send_control(utf8(std::span<const std::uint8_t>(output)));
}

#ifdef SUPERCONNECT_HAS_RUST_RECEIVER_PROGRESS
ReceiverProgressFeedbackResult ReceiverSession::publish_receiver_progress(
    std::uint64_t sessionGeneration,
    std::uint64_t decoderGeneration,
    const ScReceiverProgressSnapshotV1& snapshot,
    bool awaitingKeyframe
) {
    if (state() != ReceiverSessionState::ready || !receiverProgressFeedback_) {
        return ReceiverProgressFeedbackResult::inactive;
    }
    return receiverProgressFeedback_->publish(
        sessionGeneration, decoderGeneration, snapshot, awaitingKeyframe
    );
}
#endif

void ReceiverSession::handshake_timer_fired(ReceiverSessionTimerContext context) {
#ifdef SUPERCONNECT_HAS_RUST_SESSION
    if (context.generation != generation_ || context.token == 0
        || context.token != handshakeTimer_) return;
    handshakeTimer_ = 0;
    apply_event(SC_SESSION_EVENT_TIMER_FIRED, 0, context.token);
#else
    static_cast<void>(context);
#endif
}

void ReceiverSession::transport_closed() {
#ifdef SUPERCONNECT_HAS_RUST_RECEIVER_PROGRESS
    if (receiverProgressFeedback_) receiverProgressFeedback_->disconnect(generation_);
#endif
#ifdef SUPERCONNECT_HAS_RUST_SESSION
    apply_event(SC_SESSION_EVENT_TRANSPORT_CLOSED);
#else
    transition(ReceiverSessionState::closed);
#endif
    cancel_active_handshake_timer();
}

void ReceiverSession::close() {
#ifdef SUPERCONNECT_HAS_RUST_RECEIVER_PROGRESS
    if (receiverProgressFeedback_) receiverProgressFeedback_->disconnect(generation_);
#endif
#ifdef SUPERCONNECT_HAS_RUST_SESSION
    if (state() == ReceiverSessionState::ready) {
        if (const auto wire = session_control(ScSessionControlWireV1{
                .kind = SC_SESSION_CONTROL_KIND_BYE_V1}); wire) {
            static_cast<void>(send_control(*wire));
        }
    }
    apply_event(SC_SESSION_EVENT_CLOSE_REQUESTED);
#else
    transition(ReceiverSessionState::closed);
#endif
    cancel_active_handshake_timer();
}

void ReceiverSession::cancel_active_handshake_timer() noexcept {
    if (handshakeTimer_ == 0) return;
    const ReceiverSessionTimerContext context{generation_, handshakeTimer_};
    handshakeTimer_ = 0;
    if (!callbacks_.onCancelHandshakeTimer) return;
    try {
        callbacks_.onCancelHandshakeTimer(context);
    } catch (...) {
        // Destruction/terminal cleanup must remain idempotent across platform callback failures.
    }
}

void ReceiverSession::handle_frame(const RustSecureInboundFrame& frame) {
    if (frame.channel == static_cast<std::uint8_t>(Channel::control)) {
        if (!frame.control) {
            fail_transport("missing canonical CONTROL classification");
            return;
        }
        handle_control(frame.payload, *frame.control);
        return;
    }
    if (frame.channel != static_cast<std::uint8_t>(Channel::video)) return;
    if (state() != ReceiverSessionState::ready) {
        if (callbacks_.onLog) callbacks_.onLog("ignored VIDEO before authentication");
        return;
    }
    const auto accessUnit = decode_received_video_access_unit(frame.payload, frame.flags);
    if (!accessUnit) {
        if (callbacks_.onLog) callbacks_.onLog("malformed or empty VIDEO access unit dropped");
        return;
    }
#ifdef SUPERCONNECT_HAS_RUST_SESSION
    if (!streamingNotified_) apply_event(SC_SESSION_EVENT_STREAMING_STARTED);
#endif
#ifdef SUPERCONNECT_HAS_RUST_RECEIVER_PROGRESS
    if (streamingNotified_ && !receiverProgressBeginAttempted_) {
        receiverProgressBeginAttempted_ = true;
        if (receiverProgressFeedback_) {
            static_cast<void>(receiverProgressFeedback_->begin(generation_));
        }
    }
#endif
    if (state() == ReceiverSessionState::ready && callbacks_.onVideoFrame) {
        callbacks_.onVideoFrame(*accessUnit);
    }
}

void ReceiverSession::handle_control(
    std::span<const std::uint8_t> payload,
    const ScControlEnvelopeV1& envelope
) {
    constexpr std::size_t kMaxControlPayload = 64U * 1024U;
    if (payload.size() > kMaxControlPayload) {
        fail_transport("CONTROL payload exceeds 64 KiB");
        return;
    }
    if (envelope.kind == SC_CONTROL_KIND_PING_V1
        || envelope.kind == SC_CONTROL_KIND_PONG_V1
        || envelope.kind == SC_CONTROL_KIND_BYE_V1) {
        const auto control = session_control(payload);
        if (!control) {
            fail_transport("malformed session control message");
            return;
        }
        if (control->kind == SC_SESSION_CONTROL_KIND_PING_V1) {
            auto reply = *control;
            reply.kind = SC_SESSION_CONTROL_KIND_PONG_V1;
            reply.presence |= SC_SESSION_CONTROL_FIELD_T1_V1;
            reply.t1 = monotonic_micros();
            if (const auto wire = session_control(reply); wire) {
                static_cast<void>(send_control(*wire));
            }
        } else if (control->kind == SC_SESSION_CONTROL_KIND_BYE_V1) {
            transport_closed();
        }
        return;
    }
    if (envelope.kind == SC_CONTROL_KIND_AUTH_V1
        || envelope.kind == SC_CONTROL_KIND_AUTH_ACK_V1
        || envelope.kind == SC_CONTROL_KIND_PAIR_SECRET_V1) {
        const auto auth = auth_control(payload);
        if (!auth) {
            fail_transport("auth_failed", SC_CONTROL_ERROR_REASON_AUTH_FAILED_V1);
            return;
        }
        if (auth->kind == SC_AUTH_WIRE_KIND_AUTH) handle_auth(*auth);
        else fail_transport("auth_failed", SC_CONTROL_ERROR_REASON_AUTH_FAILED_V1);
        return;
    }
    if (envelope.kind == SC_CONTROL_KIND_HELLO_V1
        || envelope.kind == SC_CONTROL_KIND_HELLO_ACK_V1) {
        const auto hello = hello_control(payload);
        if (!hello) {
            fail_transport("malformed canonical hello");
            return;
        }
        if (hello->kind == SC_SESSION_HELLO_KIND_HELLO_V1) handle_hello(*hello);
        else fail_transport("unexpected hello_ack");
        return;
    }
    if (envelope.kind == SC_CONTROL_KIND_VIDEO_CONFIG_V1) {
        const auto config = video_config_control(payload);
        if (!config) {
            fail_transport("invalid video_config");
            return;
        }
        if (state() == ReceiverSessionState::ready && callbacks_.onVideoConfig) {
            callbacks_.onVideoConfig(*config);
        }
        return;
    }
    if (envelope.kind == SC_CONTROL_KIND_RECOVERY_ANCHOR_V1) {
        handle_recovery_anchor(envelope);
        return;
    }
#ifdef SUPERCONNECT_HAS_RUST_CAPABILITY
    if (envelope.kind == SC_CONTROL_KIND_CAPABILITY_V1) {
        handle_capability(utf8(payload));
        return;
    } else if (envelope.kind == SC_CONTROL_KIND_CAPABILITY_INTENT_PROFILE_V2_V1) {
        handle_capability_intent_profile_v2(utf8(payload));
        return;
    } else if (envelope.kind == SC_CONTROL_KIND_CAPABILITY_INTENT_V2_V1) {
        handle_capability_intent_v2(utf8(payload));
        return;
    }
#endif
    fail_transport("unexpected typed CONTROL message");
}

void ReceiverSession::handle_hello(const ScSessionHelloWireV1& hello) {
    const auto peer = text(hello.peer_id);
    if (peer.empty()) {
        fail_transport("auth_required", SC_CONTROL_ERROR_REASON_AUTH_REQUIRED_V1);
        return;
    }
    if (!loopbackPeer_ && !authenticator_) {
        fail_transport("auth_required", SC_CONTROL_ERROR_REASON_AUTH_REQUIRED_V1);
        return;
    }
    RustSecureConnectionEffectBatch recordVersionEffects;
    if (!sessionCore_ || sessionCore_->observe_record_version(
            hello.record_version, recordVersionEffects) != SC_OK) {
        fail_transport("SC-RECORD-v1 required");
        return;
    }
    execute_effects(recordVersionEffects);
    if (state() == ReceiverSessionState::failed) return;
#ifdef SUPERCONNECT_HAS_RUST_CAPABILITY
    if (!begin_capability(
            hello.capability_version == 0 ? std::nullopt
                : std::optional(hello.capability_version),
            hello.capability_intent_version == 0 ? std::nullopt
                : std::optional(hello.capability_intent_version),
            hello.projection)) return;
#endif
    if (remotePeerId_.empty()) {
        remotePeerId_ = peer;
        remoteDeviceName_ = hello.device_name.length == 0 ? "Mac" : text(hello.device_name);
    }
    std::uint64_t peerKey = 0;
    if (hello.presence & SC_SESSION_HELLO_FIELD_ENROLLMENT_KEY_V1) {
        peerKey = add_bytes_artifact(std::vector<std::uint8_t>(
            std::begin(hello.enrollment_key), std::end(hello.enrollment_key)));
        if (peerKey == 0) return;
    }
    apply_peer_hello(
        std::span(reinterpret_cast<const std::uint8_t*>(peer.data()), peer.size()),
        hello.auth_version, peerKey
    );
    if (peerKey != 0) remove_artifact(peerKey);
}

void ReceiverSession::handle_auth(const ScAuthWireMessageV1& message) {
    const auto proofArtifact = add_bytes_artifact(
        std::vector<std::uint8_t>(std::begin(message.proof), std::end(message.proof))
    );
    const auto nonceArtifact = add_bytes_artifact(
        std::vector<std::uint8_t>(std::begin(message.challenge), std::end(message.challenge))
    );
    if (proofArtifact == 0 || nonceArtifact == 0) return;
#ifdef SUPERCONNECT_HAS_RUST_SESSION
    apply_event(SC_SESSION_EVENT_PEER_AUTH, 0, proofArtifact, nonceArtifact);
#endif
    remove_artifact(proofArtifact);
    remove_artifact(nonceArtifact);
}

bool ReceiverSession::send_control(std::string json) {
    const auto frame = seal_frame(Channel::control, 0, bytes(json));
    return frame && callbacks_.send && callbacks_.send(*frame, false);
}

bool ReceiverSession::send_final_ack(std::string json, std::uint64_t operation) {
    const auto frame = seal_frame(Channel::control, 0, bytes(json));
    return operation != 0 && frame && callbacks_.sendFinalAckAndWait
        && callbacks_.sendFinalAckAndWait(*frame, operation, generation_);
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

void ReceiverSession::transition(ReceiverSessionState next) {
    const auto previous = state_.exchange(next);
    if (previous != next && callbacks_.onState) callbacks_.onState(next);
}

}  // namespace superconnect
