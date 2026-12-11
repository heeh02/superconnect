#include "core/receiver_session.hpp"
#include "superconnect_control_envelope.h"
#include <algorithm>
#include <array>
#include <utility>
namespace superconnect {
namespace {
std::optional<std::string> auth_control(ScAuthWireMessageV1 value) {
    value.struct_size = sizeof(value);
    value.api_version = SC_API_VERSION_V1;
    std::size_t needed = 0;
    if (sc_auth_wire_encode_v1(&value, nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL
        || needed == 0 || needed > 256) return std::nullopt;
    std::array<std::uint8_t, 256> output{};
    const auto capacity = needed;
    if (sc_auth_wire_encode_v1(&value, output.data(), capacity, &needed) != SC_OK
        || needed != capacity) return std::nullopt;
    return std::string(reinterpret_cast<const char*>(output.data()), needed);
}
bool set_text(ScSessionHelloTextV1& output, std::string_view value) {
    if (value.empty() || value.size() > std::size(output.bytes)) return false;
    output.length = static_cast<std::uint32_t>(value.size());
    std::copy(value.begin(), value.end(), output.bytes);
    return true;
}
std::optional<std::string> hello_control(const ScSessionHelloWireV1& value) {
    std::size_t needed = 0;
    if (sc_session_hello_wire_encode_v1(&value, nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL
        || needed == 0 || needed > 4096) return std::nullopt;
    std::array<std::uint8_t, 4096> output{};
    const auto capacity = needed;
    if (sc_session_hello_wire_encode_v1(&value, output.data(), capacity, &needed) != SC_OK
        || needed != capacity) return std::nullopt;
    return std::string(reinterpret_cast<const char*>(output.data()), needed);
}
}  // namespace
#ifdef SUPERCONNECT_HAS_RUST_SESSION
void ReceiverSession::apply_event(
    std::uint32_t type,
    std::uint64_t operation,
    std::uint64_t first,
    std::uint64_t second,
    std::uint64_t third,
    bool flag
) {
    if (!sessionCore_ || !sessionCore_->available()) return;
    RustSecureConnectionEffectBatch effects;
    const RustSessionEvent event{
        .type = type,
        .generation = generation_,
        .operation = operation,
        .first = first,
        .second = second,
        .third = third,
        .flag = flag,
    };
    if (sessionCore_->apply(event, effects) != SC_OK) {
        if (callbacks_.onLog) callbacks_.onLog("Rust session rejected platform event");
        wireFailureOverride_ = "auth_failed";
        wireFailureReason_ = SC_CONTROL_ERROR_REASON_AUTH_FAILED_V1;
        RustSecureConnectionEffectBatch terminal;
        const RustSessionEvent transportFailed{
            .type = SC_SESSION_EVENT_TRANSPORT_FAILED,
            .generation = generation_,
        };
        if (type != SC_SESSION_EVENT_TRANSPORT_FAILED
            && sessionCore_->apply(transportFailed, terminal) == SC_OK) {
            execute_effects(terminal);
        } else {
            transition(ReceiverSessionState::failed);
            if (callbacks_.onCloseTransport && !closeRequested_) {
                closeRequested_ = true;
                callbacks_.onCloseTransport();
            }
        }
        return;
    }
    execute_effects(effects);
    sync_projected_state();
}
void ReceiverSession::apply_peer_hello(
    std::span<const std::uint8_t> identity,
    std::uint16_t authVersion,
    std::uint64_t peerEnrollmentKey
) {
    if (!sessionCore_ || !sessionCore_->available()) return;
    RustSecureConnectionEffectBatch effects;
    const RustSessionEvent event{
        .type = SC_SESSION_EVENT_PEER_HELLO,
        .generation = generation_,
        .first = peerEnrollmentKey,
        .auth_version = authVersion,
        .identity = identity,
    };
    if (sessionCore_->apply(event, effects) != SC_OK) {
        fail_transport("auth_required", SC_CONTROL_ERROR_REASON_AUTH_REQUIRED_V1);
        return;
    }
    execute_effects(effects);
    sync_projected_state();
}
void ReceiverSession::sync_projected_state() {
    ScSecureConnectionSnapshotV1 snapshot{};
    if (!sessionCore_ || sessionCore_->snapshot(snapshot) != SC_OK) return;
    switch (snapshot.session_phase) {
    case SC_SESSION_PHASE_IDLE:
    case SC_SESSION_PHASE_TRANSPORT:
    case SC_SESSION_PHASE_HELLO:
        transition(ReceiverSessionState::waitingHello);
        break;
    case SC_SESSION_PHASE_CREDENTIAL:
    case SC_SESSION_PHASE_ENROLLMENT:
    case SC_SESSION_PHASE_MUTUAL_AUTH:
    case SC_SESSION_PHASE_ADMISSION:
    case SC_SESSION_PHASE_FINAL_ACK:
    case SC_SESSION_PHASE_CAPABILITY_COMMIT:
        transition(ReceiverSessionState::authenticating);
        break;
    case SC_SESSION_PHASE_READY:
    case SC_SESSION_PHASE_STREAMING:
        transition(ReceiverSessionState::ready);
        break;
    case SC_SESSION_PHASE_CLOSING:
    case SC_SESSION_PHASE_CLOSED:
        transition(ReceiverSessionState::closed);
        break;
    case SC_SESSION_PHASE_FATAL:
        transition(ReceiverSessionState::failed);
        break;
    default:
        if (callbacks_.onLog) callbacks_.onLog("Rust session returned an unknown phase");
        transition(ReceiverSessionState::failed);
        if (callbacks_.onCloseTransport && !closeRequested_) {
            closeRequested_ = true;
            callbacks_.onCloseTransport();
        }
        break;
    }
}
void ReceiverSession::execute_effects(const RustSecureConnectionEffectBatch& effects) {
    if (effects.prepareRecordOperation) {
        auto material = authenticator_
            ? authenticator_->record_material(remotePeerId_) : std::nullopt;
        RustSecureConnectionEffectBatch next;
        const auto status = sessionCore_->record_material_prepared(
            *effects.prepareRecordOperation,
            material ? &*material : nullptr,
            next
        );
        if (material) material->zeroize();
        if (authenticator_) authenticator_->reset();
        if (status != SC_OK) {
            fail_transport("record context preparation failed");
            return;
        }
        execute_effects(next);
    }
    if (effects.activateRecordOperation) {
        RustSecureConnectionEffectBatch next;
        if (sessionCore_->records_activated(
                *effects.activateRecordOperation, true, next) != SC_OK) {
            fail_transport("record activation failed");
            return;
        }
        execute_effects(next);
    }
    bool closeTransport = false;
    for (std::size_t index = 0; index < effects.sessionCount; ++index) {
        const auto& effect = effects.session[index];
        switch (effect.type) {
        case SC_SESSION_EFFECT_OPEN_TRANSPORT:
            apply_event(SC_SESSION_EVENT_TRANSPORT_OPENED, effect.operation);
            break;
        case SC_SESSION_EFFECT_ARM_HANDSHAKE_TIMER: {
            const ReceiverSessionTimerContext context{generation_, effect.timer_token};
            if (handshakeTimer_ != 0 || effect.timer_token == 0
                || !callbacks_.onArmHandshakeTimer) {
                fail_transport("auth_failed", SC_CONTROL_ERROR_REASON_AUTH_FAILED_V1);
                return;
            }
            handshakeTimer_ = effect.timer_token;
            bool armed = false;
            try {
                armed = callbacks_.onArmHandshakeTimer(context);
            } catch (...) {
                armed = false;
            }
            if (!armed) {
                handshakeTimer_ = 0;
                fail_transport("auth_failed", SC_CONTROL_ERROR_REASON_AUTH_FAILED_V1);
                return;
            }
            break;
        }
        case SC_SESSION_EFFECT_CANCEL_HANDSHAKE_TIMER: {
            if (handshakeTimer_ != effect.timer_token) break;
            const ReceiverSessionTimerContext context{generation_, effect.timer_token};
            handshakeTimer_ = 0;
            if (!callbacks_.onCancelHandshakeTimer) break;
            try {
                callbacks_.onCancelHandshakeTimer(context);
            } catch (...) {
                fail_transport("auth_failed", SC_CONTROL_ERROR_REASON_AUTH_FAILED_V1);
                return;
            }
            break;
        }
        case SC_SESSION_EFFECT_LOAD_CREDENTIAL: {
            auto state = ReceiverAuthenticator::CredentialState::unavailable;
            if (authenticator_) state = authenticator_->load_credential(remotePeerId_);
            std::uint32_t value = SC_SESSION_CREDENTIAL_UNAVAILABLE;
            std::uint64_t credential = 0;
            if (state == ReceiverAuthenticator::CredentialState::missing) {
                value = SC_SESSION_CREDENTIAL_MISSING;
            } else if (state == ReceiverAuthenticator::CredentialState::present) {
                value = SC_SESSION_CREDENTIAL_PRESENT;
                credential = add_opaque_artifact();
                if (credential == 0) break;
            }
            RustSecureConnectionEffectBatch next;
            RustSessionEvent event{
                .type = SC_SESSION_EVENT_CREDENTIAL_LOADED,
                .credential_state = value,
                .generation = generation_,
                .operation = effect.operation,
                .first = credential,
            };
            if (sessionCore_->apply(event, next) == SC_OK) execute_effects(next);
            else fail_transport("auth_failed", SC_CONTROL_ERROR_REASON_AUTH_FAILED_V1);
            break;
        }
        case SC_SESSION_EFFECT_REQUEST_ENROLLMENT_APPROVAL: {
            const bool timerReplaced = callbacks_.onPairingPrompt
                && callbacks_.onPairingPrompt();
            const bool approved = timerReplaced && authenticator_
                && authenticator_->approve_enrollment(remotePeerId_, remoteDeviceName_);
            if (callbacks_.onEnrollmentDecision) callbacks_.onEnrollmentDecision(approved);
            apply_event(SC_SESSION_EVENT_ENROLLMENT_APPROVED, effect.operation, 0, 0, 0, approved);
            break;
        }
        case SC_SESSION_EFFECT_PREPARE_ENROLLMENT: {
            const auto* peerKey = bytes_artifact(effect.peer_enrollment_key);
            const auto prepared = peerKey && authenticator_
                ? authenticator_->prepare_enrollment(remotePeerId_, *peerKey)
                : std::nullopt;
            if (!prepared) {
                fail_transport("pairing_rejected", SC_CONTROL_ERROR_REASON_PAIRING_REJECTED_V1);
                break;
            }
            const auto credential = add_opaque_artifact();
            const auto challenge = add_challenge_artifact(*prepared);
            const auto envelope = add_challenge_artifact(*prepared);
            if (credential != 0 && challenge != 0 && envelope != 0) {
                apply_event(
                    SC_SESSION_EVENT_ENROLLMENT_PREPARED,
                    effect.operation, credential, challenge, envelope
                );
            }
            break;
        }
        case SC_SESSION_EFFECT_GENERATE_CHALLENGE: {
            const auto challenge = authenticator_
                ? authenticator_->generate_challenge(remotePeerId_) : std::nullopt;
            const auto artifact = challenge ? add_challenge_artifact(*challenge) : 0;
            if (artifact == 0) fail_transport(
                "pairing_rejected", SC_CONTROL_ERROR_REASON_PAIRING_REJECTED_V1);
            else apply_event(SC_SESSION_EVENT_CHALLENGE_GENERATED, effect.operation, artifact);
            break;
        }
        case SC_SESSION_EFFECT_SEND_HELLO_ACK: {
            const auto* challenge = effect.challenge == 0
                ? nullptr : challenge_artifact(effect.challenge);
            if ((effect.challenge != 0 && challenge == nullptr) || !send_hello_ack(challenge)) {
                fail_transport("ack_failed", SC_CONTROL_ERROR_REASON_ACK_FAILED_V1);
            }
            break;
        }
        case SC_SESSION_EFFECT_SEND_ENROLLMENT: {
            const auto* value = challenge_artifact(effect.envelope);
            ScAuthWireMessageV1 message{};
            message.kind = SC_AUTH_WIRE_KIND_PAIR_SECRET;
            if (value) {
                std::copy(value->encryptedSecret.begin(), value->encryptedSecret.end(),
                          message.sealed_secret);
                std::copy(value->salt.begin(), value->salt.end(), message.pairing_salt);
                std::copy(value->aeadNonce.begin(), value->aeadNonce.end(), message.aead_nonce);
            }
            const auto wire = value ? auth_control(message) : std::nullopt;
            if (!wire || !send_control(*wire)) {
                fail_transport("ack_failed", SC_CONTROL_ERROR_REASON_ACK_FAILED_V1);
            }
            break;
        }
        case SC_SESSION_EFFECT_VERIFY_PEER_PROOF: {
            const auto* challenge = challenge_artifact(effect.challenge);
            const auto* proof = bytes_artifact(effect.proof);
            const bool valid = challenge && proof && authenticator_
                && authenticator_->verify_peer(remotePeerId_, challenge->nonce, *proof);
            apply_event(SC_SESSION_EVENT_PEER_PROOF_VERIFIED, effect.operation, 0, 0, 0, valid);
            break;
        }
        case SC_SESSION_EFFECT_CLAIM_ADMISSION: {
            const auto claim = callbacks_.onAuthenticationReady
                ? callbacks_.onAuthenticationReady() : std::nullopt;
            if (claim && *claim != 0) {
                apply_event(SC_SESSION_EVENT_ADMISSION_CLAIM_SUCCEEDED,
                            effect.operation, *claim);
            } else {
                apply_event(SC_SESSION_EVENT_ADMISSION_CLAIM_FAILED, effect.operation);
            }
            break;
        }
        case SC_SESSION_EFFECT_CREATE_MUTUAL_PROOF: {
            const auto* peerNonce = bytes_artifact(effect.challenge);
            const auto proof = peerNonce && authenticator_
                ? authenticator_->create_mutual_proof(remotePeerId_, *peerNonce)
                : std::nullopt;
            const auto artifact = proof ? add_bytes_artifact(
                std::vector<std::uint8_t>(proof->begin(), proof->end())
            ) : 0;
            if (artifact == 0) fail_transport(
                "auth_failed", SC_CONTROL_ERROR_REASON_AUTH_FAILED_V1);
            else apply_event(SC_SESSION_EVENT_MUTUAL_PROOF_CREATED, effect.operation, artifact);
            break;
        }
        case SC_SESSION_EFFECT_WRITE_CREDENTIAL: {
            const bool written = authenticator_
                && authenticator_->write_credential(remotePeerId_);
            apply_event(SC_SESSION_EVENT_CREDENTIAL_WRITE_COMPLETED,
                        effect.operation, 0, 0, 0, written);
            break;
        }
        case SC_SESSION_EFFECT_CANCEL_CREDENTIAL_WRITE:
            if (authenticator_) authenticator_->reset();
            break;
        case SC_SESSION_EFFECT_SUBMIT_FINAL_AUTH_ACK: {
            const auto* proof = bytes_artifact(effect.proof);
            ScAuthWireMessageV1 message{};
            message.kind = SC_AUTH_WIRE_KIND_AUTH_ACK;
            if (proof && proof->size() == SC_AUTH_PROOF_BYTES) {
                std::copy(proof->begin(), proof->end(), message.proof);
            }
            const auto wire = proof && proof->size() == SC_AUTH_PROOF_BYTES
                ? auth_control(message) : std::nullopt;
            const bool sent = wire && send_final_ack(*wire, effect.operation);
            apply_event(SC_SESSION_EVENT_FINAL_ACK_SUBMITTED,
                        effect.operation, 0, 0, 0, sent);
            break;
        }
        case SC_SESSION_EFFECT_SUBMIT_FINAL_HELLO_ACK: {
            const bool sent = send_hello_ack(nullptr, effect.operation);
            apply_event(SC_SESSION_EVENT_FINAL_ACK_SUBMITTED,
                        effect.operation, 0, 0, 0, sent);
            break;
        }
        case SC_SESSION_EFFECT_COMMIT_CAPABILITIES: {
#ifdef SUPERCONNECT_HAS_RUST_CAPABILITY
            begin_capability_commit(effect.operation);
#else
            apply_event(SC_SESSION_EVENT_CAPABILITIES_COMMITTED,
                        effect.operation, 0, 0, 0, false);
#endif
            break;
        }
        case SC_SESSION_EFFECT_NOTIFY_READY:
            if (!loopbackPeer_ && !records_active()) {
                fail_transport("Ready without active SC-RECORD-v1");
                return;
            }
            if (!readyNotified_) {
                readyNotified_ = true;
                transition(ReceiverSessionState::ready);
                clear_artifacts();
                if (callbacks_.onReady) callbacks_.onReady();
            }
            break;
        case SC_SESSION_EFFECT_NOTIFY_STREAMING:
            streamingNotified_ = true;
            break;
        case SC_SESSION_EFFECT_CLOSE_TRANSPORT:
            closeTransport = true;
            break;
        case SC_SESSION_EFFECT_NOTIFY_CLOSED:
            if (authenticator_) authenticator_->reset();
            clear_artifacts();
            transition(ReceiverSessionState::closed);
            break;
        case SC_SESSION_EFFECT_RELEASE_ADMISSION:
            if (callbacks_.onReleaseAdmission) {
                callbacks_.onReleaseAdmission(effect.admission_claim);
            }
            break;
        case SC_SESSION_EFFECT_NOTIFY_FATAL:
            notify_fatal(effect.fatal_reason);
            break;
        default:
            wireFailureOverride_ = "auth_failed";
            wireFailureReason_ = SC_CONTROL_ERROR_REASON_AUTH_FAILED_V1;
            notify_fatal(SC_SESSION_FATAL_TRANSPORT_FAILED);
            closeTransport = true;
            break;
        }
    }
    if (closeTransport && callbacks_.onCloseTransport && !closeRequested_) {
        closeRequested_ = true;
        callbacks_.onCloseTransport();
    }
}
#else
void ReceiverSession::apply_event(
    std::uint32_t, std::uint64_t, std::uint64_t, std::uint64_t, std::uint64_t, bool
) {}
void ReceiverSession::apply_peer_hello(
    std::span<const std::uint8_t>, std::uint16_t, std::uint64_t
) {}
#endif
bool ReceiverSession::send_hello_ack(
    const AuthChallenge* challenge,
    std::uint64_t finalOperation
) {
    ScSessionHelloWireV1 ack{};
    ack.struct_size = sizeof(ack);
    ack.api_version = SC_API_VERSION_V1;
    ack.kind = SC_SESSION_HELLO_KIND_HELLO_ACK_V1;
    ack.supported_roles = SC_SESSION_HELLO_ROLE_RECEIVER_V1;
    ack.protocol_version = 2;
    ack.auth_version = 1;
    ack.record_version = 1;
#ifdef SUPERCONNECT_HAS_RUST_CAPABILITY
    ack.capability_version = 1;
    ack.capability_intent_version = 2;
#endif
    ack.frame_meta_version = 2;
    ack.media_recovery_version = 1;
    ack.accepted_role = SC_SESSION_HELLO_ROLE_RECEIVER_V1;
    ack.presence = SC_SESSION_HELLO_FIELD_CAPS_V1;
    ack.codecs = SC_SESSION_HELLO_CODEC_H264_V1;
    ack.caps_presence = SC_SESSION_HELLO_CAP_SCREEN_WIDTH_V1
        | SC_SESSION_HELLO_CAP_SCREEN_HEIGHT_V1 | SC_SESSION_HELLO_CAP_SCALE_V1
        | SC_SESSION_HELLO_CAP_REFRESH_RATE_V1 | SC_SESSION_HELLO_CAP_PEN_V1;
    ack.screen_width = static_cast<std::uint32_t>(caps_.width);
    ack.screen_height = static_cast<std::uint32_t>(caps_.height);
    ack.scale = caps_.scale;
    ack.refresh_rate = static_cast<std::uint32_t>(caps_.refreshRate);
    if (!set_text(ack.legacy_role, "windows") || !set_text(ack.peer_id, peerId_)
        || !set_text(ack.platform, "windows") || !set_text(ack.device_name, deviceName_)) {
        return false;
    }
    if (challenge != nullptr) {
        ack.presence |= SC_SESSION_HELLO_FIELD_CHALLENGE_V1
            | SC_SESSION_HELLO_FIELD_NEEDS_PAIRING_V1;
        std::copy(challenge->nonce.begin(), challenge->nonce.end(), ack.challenge);
        ack.needs_pairing = challenge->enrollment ? 1 : 0;
        if (challenge->enrollment) {
            ack.presence |= SC_SESSION_HELLO_FIELD_ENROLLMENT_KEY_V1;
            std::copy(challenge->ephemeralPublicKey.begin(),
                      challenge->ephemeralPublicKey.end(), ack.enrollment_key);
        }
    }
    const auto wire = hello_control(ack);
    return wire && (finalOperation == 0
        ? send_control(*wire) : send_final_ack(*wire, finalOperation));
}
}  // namespace superconnect
