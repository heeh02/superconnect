#include "core/source_session.hpp"

#include "core/rust_auth_v1.hpp"
#include "superconnect_control_envelope.h"

#include <algorithm>
#include <array>

namespace superconnect {
namespace {

template<typename Value, typename Encoder>
std::optional<std::string> encode_value(Value value, Encoder encoder, std::size_t maximum) {
    std::size_t needed = 0;
    if (encoder(&value, nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL
        || needed == 0 || needed > maximum) return std::nullopt;
    std::vector<std::uint8_t> bytes(needed);
    const auto capacity = needed;
    if (encoder(&value, bytes.data(), bytes.size(), &needed) != SC_OK
        || needed != capacity) return std::nullopt;
    return std::string(reinterpret_cast<const char*>(bytes.data()), bytes.size());
}

void set_text(ScSessionHelloTextV1& output, std::string_view value) noexcept {
    output.length = static_cast<std::uint32_t>(value.size());
    std::copy(value.begin(), value.end(), output.bytes);
}

void set_field(ScSessionEventV1& event, std::uint64_t bit, std::uint64_t value,
               std::uint64_t& destination) noexcept {
    if (value == 0) return;
    event.presence |= bit;
    destination = value;
}

ScSessionEventV1 event_base(std::uint32_t type, std::uint64_t generation) noexcept {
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

}  // namespace

std::optional<std::string> SourceSession::encode_hello(const ScSessionEffectV1& effect) {
    if (effect.media_role != SC_SESSION_MEDIA_ROLE_HOST
        || effect.local_enrollment_key == 0 || effect.auth_version == 0) {
        return std::nullopt;
    }
    const auto publicKey = authenticator_->local_enrollment_public_key();
    if (!publicKey || std::all_of(publicKey->begin(), publicKey->end(), [](auto value) {
            return value == 0;
        })) return std::nullopt;

    ScSessionHelloWireV1 hello{};
    hello.struct_size = sizeof(hello);
    hello.api_version = SC_API_VERSION_V1;
    hello.kind = SC_SESSION_HELLO_KIND_HELLO_V1;
    hello.supported_roles = SC_SESSION_HELLO_ROLE_SOURCE_V1;
    hello.presence = SC_SESSION_HELLO_FIELD_CAPS_V1
        | SC_SESSION_HELLO_FIELD_ENROLLMENT_KEY_V1;
    hello.protocol_version = 2;
    hello.auth_version = effect.auth_version;
    hello.record_version = 1;
    hello.capability_version = 1;
    hello.capability_intent_version = SC_CAPABILITY_INTENT_API_VERSION_V2;
    hello.frame_meta_version = 2;
    hello.media_recovery_version = 0;
    hello.desired_role = SC_SESSION_HELLO_ROLE_SOURCE_V1;
    hello.projection = SC_SESSION_HELLO_PROJECTION_MIRROR_V1;
    hello.codecs = SC_SESSION_HELLO_CODEC_H264_V1;
    hello.caps_presence = SC_SESSION_HELLO_CAP_MAX_WIDTH_V1
        | SC_SESSION_HELLO_CAP_MAX_HEIGHT_V1;
    hello.max_width = videoConfig_.width;
    hello.max_height = videoConfig_.height;
    set_text(hello.legacy_role, "windows");
    set_text(hello.peer_id, localPeerId_);
    set_text(hello.platform, "windows");
    set_text(hello.device_name, deviceName_);
    std::copy(publicKey->begin(), publicKey->end(), hello.enrollment_key);
    return encode_value(hello, sc_session_hello_wire_encode_v1, 4096);
}

std::optional<std::string> SourceSession::encode_auth(
    std::uint8_t kind,
    std::span<const std::uint8_t> proof,
    std::span<const std::uint8_t> challenge
) const {
    if (proof.size() != SC_AUTH_PROOF_BYTES || challenge.size() != SC_AUTH_NONCE_BYTES) {
        return std::nullopt;
    }
    ScAuthWireMessageV1 message{};
    message.struct_size = sizeof(message);
    message.api_version = SC_API_VERSION_V1;
    message.kind = kind;
    std::copy(proof.begin(), proof.end(), message.proof);
    std::copy(challenge.begin(), challenge.end(), message.challenge);
    return encode_value(message, sc_auth_wire_encode_v1, 256);
}

void SourceSession::send_hello(const ScSessionEffectV1& effect) {
    const auto wire = encode_hello(effect);
    if (!wire || !send_control(std::span(
            reinterpret_cast<const std::uint8_t*>(wire->data()), wire->size()))) {
        fail("source canonical hello write failed");
    }
}

void SourceSession::load_credential(const ScSessionEffectV1& effect) {
    if (effect.operation == 0 || peerId_.empty()) {
        fail("source credential load effect missing identity");
        return;
    }
    const auto state = authenticator_->load_credential(peerId_);
    auto event = event_base(SC_SESSION_EVENT_CREDENTIAL_LOADED, generation_);
    set_field(event, SC_SESSION_FIELD_OPERATION, effect.operation, event.operation);
    switch (state) {
    case SourceAuthenticator::CredentialState::missing:
        event.credential_state = SC_SESSION_CREDENTIAL_MISSING;
        break;
    case SourceAuthenticator::CredentialState::present: {
        event.credential_state = SC_SESSION_CREDENTIAL_PRESENT;
        const auto credential = add_artifact({});
        if (credential == 0) {
            fail("source credential artifact allocation failed");
            return;
        }
        set_field(event, SC_SESSION_FIELD_CREDENTIAL, credential, event.credential);
        break;
    }
    case SourceAuthenticator::CredentialState::unavailable:
        event.credential_state = SC_SESSION_CREDENTIAL_UNAVAILABLE;
        break;
    }
    RustSecureConnectionEffectBatch effects;
    if (connection_->apply_raw(event, effects) != SC_OK) {
        fail("source credential result rejected");
        return;
    }
    execute(effects);
}

void SourceSession::create_auth_proof(const ScSessionEffectV1& effect) {
    const auto* challenge = artifact(effect.challenge);
    if (effect.operation == 0 || !challenge || challenge->size() != SC_AUTH_NONCE_BYTES
        || peerId_.empty()) {
        fail("source auth proof effect missing challenge");
        return;
    }
    const auto result = authenticator_->create_auth_proof(peerId_, *challenge);
    if (!result) {
        fail("source auth proof creation failed");
        return;
    }
    const auto proof = add_artifact(std::span(result->proof));
    const auto localChallenge = add_artifact(std::span(result->localChallenge));
    auto temporary = *result;
    temporary.proof.fill(0);
    temporary.localChallenge.fill(0);
    if (proof == 0 || localChallenge == 0) {
        fail("source auth proof artifact allocation failed");
        return;
    }
    auto event = event_base(SC_SESSION_EVENT_AUTH_PROOF_CREATED, generation_);
    set_field(event, SC_SESSION_FIELD_OPERATION, effect.operation, event.operation);
    set_field(event, SC_SESSION_FIELD_PROOF, proof, event.proof);
    set_field(event, SC_SESSION_FIELD_LOCAL_CHALLENGE, localChallenge, event.local_challenge);
    RustSecureConnectionEffectBatch effects;
    if (connection_->apply_raw(event, effects) != SC_OK) {
        fail("source auth proof result rejected");
        return;
    }
    execute(effects);
}

void SourceSession::send_auth(const ScSessionEffectV1& effect) {
    const auto* proof = artifact(effect.proof);
    const auto* challenge = artifact(effect.challenge);
    if (!proof || !challenge) {
        fail("source auth write effect missing artifact");
        return;
    }
    const auto wire = encode_auth(SC_AUTH_WIRE_KIND_AUTH, *proof, *challenge);
    if (!wire || !send_control(std::span(
            reinterpret_cast<const std::uint8_t*>(wire->data()), wire->size()))) {
        fail("source canonical auth write failed");
    }
}

void SourceSession::verify_mutual_proof(const ScSessionEffectV1& effect) {
    const auto* challenge = artifact(effect.challenge);
    const auto* proof = artifact(effect.proof);
    if (effect.operation == 0 || !challenge || !proof || peerId_.empty()) {
        fail("source mutual proof effect missing artifact");
        return;
    }
    const bool valid = challenge->size() == SC_AUTH_NONCE_BYTES
        && proof->size() == SC_AUTH_PROOF_BYTES
        && authenticator_->verify_mutual_proof(peerId_, *challenge, *proof);
    auto event = event_base(SC_SESSION_EVENT_MUTUAL_PROOF_VERIFIED, generation_);
    set_field(event, SC_SESSION_FIELD_OPERATION, effect.operation, event.operation);
    event.valid = valid ? 1 : 0;
    RustSecureConnectionEffectBatch effects;
    if (connection_->apply_raw(event, effects) != SC_OK) {
        fail("source mutual proof result rejected");
        return;
    }
    execute(effects);
}

void SourceSession::write_credential(const ScSessionEffectV1& effect) {
    if (effect.operation == 0 || peerId_.empty()) {
        fail("source credential write effect missing identity");
        return;
    }
    const bool success = authenticator_->write_credential(peerId_);
    auto event = event_base(SC_SESSION_EVENT_CREDENTIAL_WRITE_COMPLETED, generation_);
    set_field(event, SC_SESSION_FIELD_OPERATION, effect.operation, event.operation);
    event.success = success ? 1 : 0;
    RustSecureConnectionEffectBatch effects;
    if (connection_->apply_raw(event, effects) != SC_OK) {
        fail("source credential write result rejected");
        return;
    }
    execute(effects);
}

}  // namespace superconnect
