#include "core/source_session.hpp"

#include "core/rust_auth_v1.hpp"
#include "core/frame_codec.hpp"
#include "superconnect_control_envelope.h"
#include "superconnect_control_envelope_types_v1.h"

#include <algorithm>
#include <array>

namespace superconnect {
namespace {

void wipe(std::span<std::uint8_t> bytes) noexcept {
    volatile std::uint8_t* cursor = bytes.data();
    while (cursor != nullptr && bytes.size() != 0) {
        *cursor++ = 0;
        bytes = bytes.subspan(1);
    }
}

std::string text(const ScSessionHelloTextV1& value) {
    if (value.length == 0 || value.length > std::size(value.bytes)) return {};
    return {reinterpret_cast<const char*>(value.bytes), value.length};
}

ScSessionEventV1 base_event(std::uint32_t type, std::uint64_t generation) noexcept {
    ScSessionEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = type;
    event.generation = generation;
    event.presence = SC_SESSION_FIELD_GENERATION;
    return event;
}

void set_identity(ScSessionEventV1& event, std::string_view value) noexcept {
    event.presence |= SC_SESSION_FIELD_IDENTITY;
    event.peer_identity.length = static_cast<std::uint32_t>(value.size());
    std::copy(value.begin(), value.end(), event.peer_identity.bytes);
}

void set_field(ScSessionEventV1& event, std::uint64_t bit, std::uint64_t value,
               std::uint64_t& destination) noexcept {
    if (value == 0) return;
    event.presence |= bit;
    destination = value;
}

}  // namespace

void SourceSession::ingest(std::span<const std::uint8_t> bytes) {
    if (terminal_ || !connection_ || bytes.empty()
        || state_ == SourceSessionState::closed || state_ == SourceSessionState::failed) return;
    bool firstPush = true;
    for (;;) {
        RustSecureInboundFrame frame;
        const auto status = connection_->push_stage(
            firstPush ? bytes : std::span<const std::uint8_t>{}, frame);
        firstPush = false;
        if (status == SC_NO_FRAME) return;
        if (status != SC_OK || frame.inboundGeneration == 0) {
            const auto stage = frame.ingressStage;
            frame.zeroize();
            fail("source staged ingress rejected [stage=" + std::string(stage)
                + " status=" + std::to_string(status) + "]");
            return;
        }
        if (frame.inboundGeneration <= lastInboundGeneration_) {
            frame.zeroize();
            fail("source staged ingress generation replay");
            return;
        }
        lastInboundGeneration_ = frame.inboundGeneration;
        route(frame);
        frame.zeroize();
        if (terminal_ || !connection_) return;
    }
}

void SourceSession::route(const RustSecureInboundFrame& frame) {
    if (frame.channel != static_cast<std::uint8_t>(Channel::control) || !frame.control) {
        fail("source accepts only canonical CONTROL during session transitions");
        return;
    }
    route_control(frame.payload, *frame.control);
}

void SourceSession::route_control(
    std::span<const std::uint8_t> payload, const ScControlEnvelopeV1& envelope
) {
    switch (envelope.kind) {
    case SC_CONTROL_KIND_HELLO_ACK_V1:
        receive_hello_ack(payload);
        break;
    case SC_CONTROL_KIND_AUTH_ACK_V1:
        receive_auth_ack(payload);
        break;
    case SC_CONTROL_KIND_PAIR_SECRET_V1:
        receive_pair_secret(payload);
        break;
    case SC_CONTROL_KIND_CAPABILITY_INTENT_PROFILE_V2_V1:
        receive_capability_profile(payload);
        break;
    case SC_CONTROL_KIND_CAPABILITY_INTENT_V2_V1:
        receive_capability_intent(payload);
        break;
    case SC_CONTROL_KIND_REQUEST_KEYFRAME_V1: {
        if (!ready_ || (!streaming_ && state_ != SourceSessionState::ready)) {
            fail("source keyframe request arrived before Ready");
            break;
        }
        ScKeyframeRequestWireV1 request{};
        request.struct_size = sizeof(request);
        request.api_version = SC_API_VERSION_V1;
        if (sc_keyframe_request_wire_decode_v1(payload.data(), payload.size(), &request) != SC_OK) {
            fail("malformed source keyframe request");
            break;
        }
        if (callbacks_.onRequestKeyframe) callbacks_.onRequestKeyframe(request.reason);
        break;
    }
    case SC_CONTROL_KIND_RECEIVER_PROGRESS_V1: {
        if (!ready_ || (!streaming_ && state_ != SourceSessionState::ready)) {
            fail("source receiver_progress arrived before Ready");
            break;
        }
        ScReceiverProgressWireV1 progress{};
        progress.struct_size = sizeof(progress);
        progress.api_version = SC_API_VERSION_V1;
        if (sc_receiver_progress_wire_decode_v1(
                payload.data(), payload.size(), &progress) != SC_OK) {
            fail("malformed source receiver_progress");
            break;
        }
        if (callbacks_.onReceiverProgress) callbacks_.onReceiverProgress(progress);
        break;
    }
    case SC_CONTROL_KIND_BYE_V1:
        transport_closed();
        break;
    case SC_CONTROL_KIND_ERROR_V1:
        fail("peer rejected source session");
        break;
    default:
        fail("unexpected typed source CONTROL");
        break;
    }
}

void SourceSession::receive_hello_ack(std::span<const std::uint8_t> payload) {
    if (!connection_ || !peerId_.empty()) {
        fail("duplicate source hello_ack");
        return;
    }
    ScSessionHelloWireV1 hello{};
    hello.struct_size = sizeof(hello);
    hello.api_version = SC_API_VERSION_V1;
    if (sc_session_hello_wire_decode_v1(payload.data(), payload.size(), &hello) != SC_OK
        || hello.kind != SC_SESSION_HELLO_KIND_HELLO_ACK_V1
        || hello.accepted_role != SC_SESSION_HELLO_ROLE_RECEIVER_V1
        || (hello.supported_roles & SC_SESSION_HELLO_ROLE_RECEIVER_V1) == 0
        || hello.protocol_version != 2 || hello.auth_version != 1
        || hello.record_version != 1 || hello.capability_version != 1
        || hello.capability_intent_version != SC_CAPABILITY_INTENT_API_VERSION_V2
        || hello.frame_meta_version < 2 || hello.needs_pairing > 1
        || (hello.presence & (SC_SESSION_HELLO_FIELD_CAPS_V1
                              | SC_SESSION_HELLO_FIELD_CHALLENGE_V1
                              | SC_SESSION_HELLO_FIELD_NEEDS_PAIRING_V1))
            != (SC_SESSION_HELLO_FIELD_CAPS_V1
                | SC_SESSION_HELLO_FIELD_CHALLENGE_V1
                | SC_SESSION_HELLO_FIELD_NEEDS_PAIRING_V1)) {
        fail("malformed canonical source hello_ack");
        return;
    }
    const auto peer = text(hello.peer_id);
    if (peer.empty() || !RustAuthV1::validate_peer_id(peer)) {
        fail("invalid source peer identity");
        return;
    }
    const bool hasPeerKey = (hello.presence & SC_SESSION_HELLO_FIELD_ENROLLMENT_KEY_V1) != 0;
    if ((hello.needs_pairing == 1) != hasPeerKey) {
        fail("source hello_ack enrollment key mismatch");
        return;
    }
    RustSecureConnectionEffectBatch versionEffects;
    if (connection_->observe_record_version(hello.record_version, versionEffects) != SC_OK) {
        fail("source peer record version rejected");
        return;
    }
    execute(versionEffects);
    peerId_ = peer;
    const auto name = text(hello.device_name);
    if (!name.empty()) peerName_ = name;
    const auto challenge = add_artifact(
        std::span<const std::uint8_t>(std::begin(hello.challenge), std::end(hello.challenge)));
    if (challenge == 0) {
        fail("source responder challenge artifact allocation failed");
        return;
    }
    if (hasPeerKey) {
        peerEnrollmentKeyArtifact_ = add_artifact(std::span<const std::uint8_t>(
            std::begin(hello.enrollment_key), std::end(hello.enrollment_key)));
        if (peerEnrollmentKeyArtifact_ == 0) {
            fail("source enrollment key artifact allocation failed");
            return;
        }
    }
    auto event = base_event(SC_SESSION_EVENT_PEER_HELLO_ACK, generation_);
    set_identity(event, peerId_);
    event.presence |= SC_SESSION_FIELD_AUTH_VERSION;
    event.auth_version = hello.auth_version;
    set_field(event, SC_SESSION_FIELD_CHALLENGE, challenge, event.challenge);
    set_field(event, SC_SESSION_FIELD_PEER_ENROLLMENT_KEY,
              peerEnrollmentKeyArtifact_, event.peer_enrollment_key);
    event.enrollment = hello.needs_pairing;
    RustSecureConnectionEffectBatch effects;
    if (connection_->apply_raw(event, effects) != SC_OK) {
        fail("source hello_ack event rejected");
        return;
    }
    if (callbacks_.advanceHandshakeTimer
        && !callbacks_.advanceHandshakeTimer(handshakeTimer_, SourceHandshakeStage::authenticating)) {
        fail("source handshake deadline expired or out of sequence");
        return;
    }
    execute(effects);
}

void SourceSession::receive_auth_ack(std::span<const std::uint8_t> payload) {
    if (peerId_.empty()) {
        fail("source auth_ack arrived before hello_ack");
        return;
    }
    ScAuthWireMessageV1 message{};
    message.struct_size = sizeof(message);
    message.api_version = SC_API_VERSION_V1;
    if (sc_auth_wire_decode_v1(payload.data(), payload.size(), &message) != SC_OK
        || message.kind != SC_AUTH_WIRE_KIND_AUTH_ACK) {
        fail("malformed source auth_ack");
        return;
    }
    const auto proof = add_artifact(
        std::span<const std::uint8_t>(std::begin(message.proof), std::end(message.proof)));
    if (proof == 0) {
        fail("source auth_ack artifact allocation failed");
        return;
    }
    auto event = base_event(SC_SESSION_EVENT_PEER_AUTH_ACK, generation_);
    set_field(event, SC_SESSION_FIELD_PROOF, proof, event.proof);
    RustSecureConnectionEffectBatch effects;
    if (connection_->apply_raw(event, effects) != SC_OK) {
        fail("source auth_ack event rejected");
        return;
    }
    execute(effects);
}

void SourceSession::receive_pair_secret(std::span<const std::uint8_t> payload) {
    if (!enrollment_ || peerEnrollmentKeyArtifact_ == 0 || peerId_.empty()) {
        fail("unexpected source pair_secret");
        return;
    }
    ScAuthWireMessageV1 message{};
    message.struct_size = sizeof(message);
    message.api_version = SC_API_VERSION_V1;
    if (sc_auth_wire_decode_v1(payload.data(), payload.size(), &message) != SC_OK
        || message.kind != SC_AUTH_WIRE_KIND_PAIR_SECRET) {
        fail("malformed source pair_secret");
        return;
    }
    const auto* peerKey = artifact(peerEnrollmentKeyArtifact_);
    const auto opened = peerKey && authenticator_->open_enrollment(
        peerId_, *peerKey,
        std::span<const std::uint8_t>(std::begin(message.sealed_secret),
                                       std::end(message.sealed_secret)),
        std::span<const std::uint8_t>(std::begin(message.pairing_salt),
                                       std::end(message.pairing_salt)),
        std::span<const std::uint8_t>(std::begin(message.aead_nonce),
                                       std::end(message.aead_nonce)));
    wipe(std::span<std::uint8_t>(reinterpret_cast<std::uint8_t*>(&message), sizeof(message)));
    if (!opened) {
        fail("source enrollment could not open pair secret");
        return;
    }
    const auto operation = enrollment_->operation;
    enrollment_.reset();
    const auto candidate = add_artifact(std::span<const std::uint8_t>{});
    if (candidate == 0) {
        fail("source candidate credential artifact allocation failed");
        return;
    }
    auto event = base_event(SC_SESSION_EVENT_ENROLLMENT_OPENED, generation_);
    set_field(event, SC_SESSION_FIELD_OPERATION, operation, event.operation);
    set_field(event, SC_SESSION_FIELD_CANDIDATE_CREDENTIAL, candidate,
              event.candidate_credential);
    RustSecureConnectionEffectBatch effects;
    if (connection_->apply_raw(event, effects) != SC_OK) {
        fail("source enrollment-opened event rejected");
        return;
    }
    execute(effects);
}

}  // namespace superconnect
