#include "core/source_session.hpp"

#include "core/rust_auth_v1.hpp"
#include "core/frame_codec.hpp"
#include "superconnect_control_envelope.h"
#include "superconnect_control_envelope_types_v1.h"

#include <algorithm>
#include <array>
#include <stdexcept>
#include <utility>

namespace superconnect {
namespace {

void wipe(std::span<std::uint8_t> bytes) noexcept {
    volatile std::uint8_t* cursor = bytes.data();
    while (cursor != nullptr && bytes.size() != 0) {
        *cursor++ = 0;
        bytes = bytes.subspan(1);
    }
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

SourceSession::SourceSession(
    std::string localPeerId,
    std::string deviceName,
    SourceVideoConfig videoConfig,
    std::shared_ptr<SourceAuthenticator> authenticator,
    SourceSessionCallbacks callbacks,
    std::uint64_t generation,
    std::uint64_t authorizedCapabilities
) : localPeerId_(std::move(localPeerId)),
    deviceName_(std::move(deviceName)),
    videoConfig_(videoConfig),
    authenticator_(std::move(authenticator)),
    callbacks_(std::move(callbacks)),
    authorizedCapabilities_(authorizedCapabilities),
    generation_(generation) {
    if (localPeerId_.empty() || localPeerId_.size() > SC_SESSION_MAX_PEER_IDENTITY_BYTES_V1
        || deviceName_.empty() || deviceName_.size() > SC_SESSION_MAX_PEER_IDENTITY_BYTES_V1
        || videoConfig_.width == 0 || videoConfig_.height == 0
        || videoConfig_.refreshRate == 0 || videoConfig_.streamEpoch == 0
        || generation_ == 0 || !authenticator_ || !callbacks_.write
        || !callbacks_.openTransport) {
        throw std::invalid_argument("invalid Windows source session configuration");
    }
}

SourceSession::~SourceSession() {
    if (connection_) connection_->close();
    clear_sensitive();
}

bool SourceSession::snapshot(ScSecureConnectionSnapshotV1& output) const noexcept {
    output = {};
    return connection_ && connection_->snapshot(output) == SC_OK;
}

bool SourceSession::records_active() const noexcept {
    ScSecureConnectionSnapshotV1 snapshot{};
    return connection_ && connection_->snapshot(snapshot) == SC_OK
        && snapshot.records_active == 1 && snapshot.invariants_hold == 1;
}

void SourceSession::start() {
    if (terminal_ || state_ != SourceSessionState::idle) return;
    begin_generation();
}

void SourceSession::begin_generation() {
    lastInboundGeneration_ = 0;
    nextArtifact_ = 2;
    transportOperation_ = 0;
    handshakeTimer_ = 0;
    peerEnrollmentKeyArtifact_ = 0;
    enrollment_.reset();
    peerId_.clear();
    peerName_ = "Receiver";
    capability_.reset();
    capabilityWrites_ = 0;
    capabilityOperation_ = 0;
    capabilityProfileReceived_ = false;
    capabilityCommitted_ = false;
    capabilityConnected_ = false;
    capabilityBindingApplied_ = false;
    capabilityFailed_ = false;
    ready_ = false;
    videoConfigReady_ = false;
    streaming_ = false;
    videoConfigWritePending_ = false;
    pendingVideoWrite_.reset();
    pendingVideoToken_ = 0;
    closeRequested_ = false;
    mediaLedger_ = std::make_unique<RustMediaLedger>(generation_, 1, 1);
    connection_ = std::make_unique<RustSecureConnection>(
        generation_, 2, 1, SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED,
        std::span(reinterpret_cast<const std::uint8_t*>(localPeerId_.data()), localPeerId_.size()),
        SC_SESSION_SIDE_INITIATOR, SC_SESSION_MEDIA_ROLE_HOST
    );
    if (!connection_->available() || !mediaLedger_->available()) {
        fail("canonical Rust source runtime unavailable");
        return;
    }
    transition(SourceSessionState::connecting);
    apply_event(base_event(SC_SESSION_EVENT_START, generation_));
}

void SourceSession::apply_event(const ScSessionEventV1& event) {
    if (!connection_) return;
    RustSecureConnectionEffectBatch effects;
    if (connection_->apply_raw(event, effects) != SC_OK) {
        fail("canonical Rust source event rejected");
        return;
    }
    execute(effects);
}

void SourceSession::execute(const RustSecureConnectionEffectBatch& effects) {
    if (terminal_) return;
    if (effects.prepareRecordOperation) {
        auto material = authenticator_->record_material(peerId_);
        RustSecureConnectionEffectBatch next;
        const auto status = connection_->record_material_prepared(
            *effects.prepareRecordOperation,
            material ? &*material : nullptr,
            next
        );
        if (material) material->zeroize();
        if (status != SC_OK) {
            fail("source SC-RECORD material preparation failed");
            return;
        }
        execute(next);
    }
    if (effects.activateRecordOperation) {
        RustSecureConnectionEffectBatch next;
        if (connection_->records_activated(*effects.activateRecordOperation, true, next) != SC_OK) {
            fail("source SC-RECORD activation failed");
            return;
        }
        execute(next);
    }
    if (effects.disposeRecords) clear_sensitive();
    for (std::size_t index = 0; index < effects.sessionCount && !terminal_; ++index) {
        execute_session(effects.session[index]);
    }
}

void SourceSession::execute_session(const ScSessionEffectV1& effect) {
    if (effect.generation != 0 && effect.generation != generation_) {
        fail("source session effect generation mismatch");
        return;
    }
    switch (effect.type) {
    case SC_SESSION_EFFECT_OPEN_TRANSPORT:
        if (effect.operation == 0 || transportOperation_ != 0) {
            fail("source transport open failed");
            return;
        }
        transportOperation_ = effect.operation;
        if (!callbacks_.openTransport(effect.operation)) {
            transportOperation_ = 0;
            fail("source transport open failed");
        }
        break;
    case SC_SESSION_EFFECT_ARM_HANDSHAKE_TIMER:
        if (handshakeTimer_ != 0 || effect.timer_token == 0
            || !callbacks_.armHandshakeTimer
            || !callbacks_.armHandshakeTimer(effect.timer_token)) {
            fail("source handshake timer arm failed");
            return;
        }
        handshakeTimer_ = effect.timer_token;
        break;
    case SC_SESSION_EFFECT_CANCEL_HANDSHAKE_TIMER:
        if (handshakeTimer_ == effect.timer_token) {
            handshakeTimer_ = 0;
            if (callbacks_.cancelHandshakeTimer) callbacks_.cancelHandshakeTimer(effect.timer_token);
        }
        break;
    case SC_SESSION_EFFECT_SEND_HELLO:
        send_hello(effect);
        break;
    case SC_SESSION_EFFECT_LOAD_CREDENTIAL:
        load_credential(effect);
        break;
    case SC_SESSION_EFFECT_OPEN_ENROLLMENT:
        if (effect.operation == 0 || effect.peer_enrollment_key == 0
            || artifact(effect.peer_enrollment_key) == nullptr) {
            fail("source enrollment effect missing peer key");
            return;
        }
        enrollment_ = Enrollment{effect.operation, effect.peer_enrollment_key};
        break;
    case SC_SESSION_EFFECT_CREATE_AUTH_PROOF:
        create_auth_proof(effect);
        break;
    case SC_SESSION_EFFECT_SEND_AUTH:
        send_auth(effect);
        break;
    case SC_SESSION_EFFECT_VERIFY_MUTUAL_PROOF:
        verify_mutual_proof(effect);
        break;
    case SC_SESSION_EFFECT_WRITE_CREDENTIAL:
        write_credential(effect);
        break;
    case SC_SESSION_EFFECT_CANCEL_CREDENTIAL_WRITE:
        authenticator_->reset();
        break;
    case SC_SESSION_EFFECT_COMMIT_CAPABILITIES:
        begin_capabilities(effect.operation);
        break;
    case SC_SESSION_EFFECT_NOTIFY_READY:
        {
            ScSecureConnectionSnapshotV1 snapshot{};
            if (!connection_ || connection_->snapshot(snapshot) != SC_OK
                || snapshot.session_phase != SC_SESSION_PHASE_READY
                || snapshot.records_active != 1 || snapshot.invariants_hold != 1) {
                fail("source Ready was not backed by active SC-RECORD");
                return;
            }
            ready_ = true;
            transition(SourceSessionState::ready);
            send_video_config();
        }
        break;
    case SC_SESSION_EFFECT_NOTIFY_STREAMING:
        streaming_ = true;
        transition(SourceSessionState::streaming);
        if (callbacks_.onStreaming) callbacks_.onStreaming();
        break;
    case SC_SESSION_EFFECT_CLOSE_TRANSPORT:
        if (!closeRequested_) {
            closeRequested_ = true;
            if (callbacks_.onCloseTransport) callbacks_.onCloseTransport();
        }
        break;
    case SC_SESSION_EFFECT_NOTIFY_CLOSED:
        finish_transport_closed();
        break;
    case SC_SESSION_EFFECT_RELEASE_ADMISSION:
        break;
    case SC_SESSION_EFFECT_NOTIFY_FATAL:
        fail("canonical Rust source session reached fatal state");
        break;
    default:
        fail("unknown canonical Rust source effect");
        break;
    }
}

void SourceSession::transport_opened(std::uint64_t operation) {
    if (terminal_ || !connection_ || operation == 0 || operation != transportOperation_) return;
    transportOperation_ = 0;
    auto event = base_event(SC_SESSION_EVENT_TRANSPORT_OPENED, generation_);
    set_field(event, SC_SESSION_FIELD_OPERATION, operation, event.operation);
    RustSecureConnectionEffectBatch effects;
    if (connection_->apply_raw(event, effects) != SC_OK) {
        fail("source transport completion rejected");
        return;
    }
    if (callbacks_.advanceHandshakeTimer
        && !callbacks_.advanceHandshakeTimer(handshakeTimer_, SourceHandshakeStage::awaitingPeer)) {
        fail("source handshake deadline expired or out of sequence");
        return;
    }
    transition(SourceSessionState::authenticating);
    execute(effects);
}

void SourceSession::handshake_timer_fired(std::uint64_t token) {
    if (terminal_ || !connection_ || token == 0 || token != handshakeTimer_) return;
    handshakeTimer_ = 0;
    auto event = base_event(SC_SESSION_EVENT_TIMER_FIRED, generation_);
    set_field(event, SC_SESSION_FIELD_TIMER_TOKEN, token, event.timer_token);
    RustSecureConnectionEffectBatch effects;
    if (connection_->apply_raw(event, effects) != SC_OK) {
        fail("source handshake timer completion rejected");
        return;
    }
    execute(effects);
}

void SourceSession::stop() {
    if (terminal_ || state_ == SourceSessionState::idle || state_ == SourceSessionState::closed) {
        return;
    }
    transition(SourceSessionState::closing);
    apply_event(base_event(SC_SESSION_EVENT_CLOSE_REQUESTED, generation_));
}

void SourceSession::transport_closed() {
    if (terminal_ || !connection_) return;
    RustSecureConnectionEffectBatch effects;
    if (connection_->apply_raw(
            base_event(SC_SESSION_EVENT_TRANSPORT_CLOSED, generation_), effects) != SC_OK) {
        fail("source transport close completion rejected");
        return;
    }
    execute(effects);
}

void SourceSession::transport_failed() {
    if (terminal_ || !connection_) return;
    RustSecureConnectionEffectBatch effects;
    if (connection_->apply_raw(
            base_event(SC_SESSION_EVENT_TRANSPORT_FAILED, generation_), effects) != SC_OK) {
        fail("source transport failure completion rejected");
        return;
    }
    execute(effects);
}

void SourceSession::finish_transport_closed() {
    if (handshakeTimer_ != 0 && callbacks_.cancelHandshakeTimer) {
        callbacks_.cancelHandshakeTimer(handshakeTimer_);
    }
    handshakeTimer_ = 0;
    transportOperation_ = 0;
    capability_.reset();
    mediaLedger_.reset();
    pendingVideoWrite_.reset();
    pendingVideoToken_ = 0;
    videoConfigWritePending_ = false;
    ready_ = false;
    videoConfigReady_ = false;
    streaming_ = false;
    clear_sensitive();
    if (connection_) connection_->close();
    connection_.reset();
    peerId_.clear();
    transition(SourceSessionState::closed);
    closeRequested_ = false;
    terminal_ = true;
}

void SourceSession::transition(SourceSessionState next) {
    if (state_ == next) return;
    state_ = next;
    if (callbacks_.onState) callbacks_.onState(next);
}

void SourceSession::handle_write_failure(std::string_view message) {
    fail(std::string(message));
}

bool SourceSession::send_control(
    std::span<const std::uint8_t> payload, std::function<void(bool)> completion
) {
    if (terminal_ || !connection_ || payload.empty()) return false;
    std::vector<std::uint8_t> frame;
    if (connection_->seal_frame(
            static_cast<std::uint8_t>(Channel::control), 0, payload, frame) != SC_OK) {
        handle_write_failure("source CONTROL was rejected by canonical SC-RECORD");
        return false;
    }
    auto callback = [this, completion = std::move(completion)](bool success) mutable {
        if (terminal_) return;
        if (completion) completion(success);
        else if (!success) handle_write_failure("source CONTROL write failed");
    };
    if (!callbacks_.write(std::move(frame), callback)) {
        callback(false);
        return false;
    }
    return true;
}

void SourceSession::clear_sensitive() noexcept {
    for (auto& [id, value] : artifacts_) {
        static_cast<void>(id);
        wipe(value.bytes);
    }
    artifacts_.clear();
    peerEnrollmentKeyArtifact_ = 0;
    enrollment_.reset();
    if (authenticator_) authenticator_->reset();
}

std::uint64_t SourceSession::add_artifact(std::span<const std::uint8_t> bytes) {
    if (nextArtifact_ == 0 || artifacts_.size() >= 32) return 0;
    const auto id = nextArtifact_++;
    Artifact value;
    value.bytes.assign(bytes.begin(), bytes.end());
    artifacts_.emplace(id, std::move(value));
    return id;
}

const std::vector<std::uint8_t>* SourceSession::artifact(std::uint64_t id) const noexcept {
    const auto found = artifacts_.find(id);
    return found == artifacts_.end() ? nullptr : &found->second.bytes;
}

std::vector<std::uint8_t>* SourceSession::artifact(std::uint64_t id) noexcept {
    const auto found = artifacts_.find(id);
    return found == artifacts_.end() ? nullptr : &found->second.bytes;
}

void SourceSession::remove_artifact(std::uint64_t id) noexcept {
    const auto found = artifacts_.find(id);
    if (found == artifacts_.end()) return;
    wipe(found->second.bytes);
    artifacts_.erase(found);
}

void SourceSession::fail(std::string message) {
    if (terminal_) return;
    if (callbacks_.onLog) callbacks_.onLog(std::move(message));
    terminal_ = true;
    ready_ = false;
    videoConfigReady_ = false;
    streaming_ = false;
    if (handshakeTimer_ != 0 && callbacks_.cancelHandshakeTimer) {
        callbacks_.cancelHandshakeTimer(handshakeTimer_);
    }
    handshakeTimer_ = 0;
    capability_.reset();
    mediaLedger_.reset();
    pendingVideoWrite_.reset();
    pendingVideoToken_ = 0;
    clear_sensitive();
    if (connection_) connection_->close();
    connection_.reset();
    if (!closeRequested_ && callbacks_.onCloseTransport) {
        closeRequested_ = true;
        callbacks_.onCloseTransport();
    }
    transition(SourceSessionState::failed);
}

}  // namespace superconnect
