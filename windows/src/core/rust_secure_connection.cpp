#include "core/rust_secure_connection.hpp"

#include <algorithm>

namespace superconnect {
namespace {

bool copy_identity(
    ScSessionPeerIdentityV1& output,
    std::span<const std::uint8_t> identity
) {
    if (identity.empty() || identity.size() > SC_SESSION_MAX_PEER_IDENTITY_BYTES_V1) return false;
    output.length = static_cast<std::uint32_t>(identity.size());
    std::copy(identity.begin(), identity.end(), output.bytes);
    return true;
}

}  // namespace

void RustSecureRecordMaterial::zeroize() noexcept {
    pairSecret.fill(0);
    responderChallenge.fill(0);
    initiatorChallenge.fill(0);
}

RustSecureConnection::RustSecureConnection(
    std::uint64_t generation,
    std::uint64_t firstOperation,
    std::uint64_t localEnrollmentKey,
    std::uint32_t origin,
    std::span<const std::uint8_t> localIdentity,
    std::uint32_t side,
    std::uint32_t mediaRole
) : generation_(generation) {
    ScSecureConnectionConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.session.struct_size = sizeof(config.session);
    config.session.api_version = SC_API_VERSION_V1;
    config.session.generation = generation;
    config.session.first_operation_id = firstOperation;
    config.session.local_enrollment_key = localEnrollmentKey;
    config.session.side = side;
    config.session.media_role = mediaRole;
    config.session.origin = origin;
    if (!copy_identity(config.session.local_identity, localIdentity)
        || sc_secure_connection_new_v1(&config, &handle_) != SC_OK) {
        handle_ = nullptr;
        generation_ = 0;
    }
}

RustSecureConnection::~RustSecureConnection() { close(); }

bool RustSecureConnection::available() const noexcept {
    std::scoped_lock lock(operationMutex_);
    return handle_ != nullptr;
}

ScStatus RustSecureConnection::drain(RustSecureConnectionEffectBatch& output) noexcept {
    output = {};
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    for (std::size_t count = 0; count < SC_SECURE_CONNECTION_MAX_EFFECTS_V1; ++count) {
        ScSecureConnectionEffectV1 effect{};
        effect.struct_size = sizeof(effect);
        effect.api_version = SC_API_VERSION_V1;
        const auto status = sc_secure_connection_pop_effect_v1(handle_, &effect);
        if (status == SC_NO_FRAME) return SC_OK;
        if (status != SC_OK) return status;
        if (effect.type != SC_SECURE_CONNECTION_EFFECT_SESSION_V1
            && effect.generation != generation_) return SC_INTERNAL_ERROR;
        switch (effect.type) {
        case SC_SECURE_CONNECTION_EFFECT_SESSION_V1:
            if (output.sessionCount >= output.session.size()) return SC_INTERNAL_ERROR;
            output.session[output.sessionCount++] = effect.session_effect;
            break;
        case SC_SECURE_CONNECTION_EFFECT_PREPARE_RECORD_CONTEXT_V1:
            if (effect.operation == 0 || output.prepareRecordOperation) return SC_INTERNAL_ERROR;
            output.prepareRecordOperation = effect.operation;
            break;
        case SC_SECURE_CONNECTION_EFFECT_ACTIVATE_RECORDS_V1:
            if (effect.operation == 0 || output.activateRecordOperation) return SC_INTERNAL_ERROR;
            output.activateRecordOperation = effect.operation;
            break;
        case SC_SECURE_CONNECTION_EFFECT_DISPOSE_RECORDS_V1:
            if (output.disposeRecords) return SC_INTERNAL_ERROR;
            output.disposeRecords = true;
            break;
        default:
            return SC_INTERNAL_ERROR;
        }
    }
    ScSecureConnectionEffectV1 extra{};
    extra.struct_size = sizeof(extra);
    extra.api_version = SC_API_VERSION_V1;
    return sc_secure_connection_pop_effect_v1(handle_, &extra) == SC_NO_FRAME
        ? SC_OK : SC_INTERNAL_ERROR;
}

ScStatus RustSecureConnection::apply(
    const RustSessionEvent& input,
    RustSecureConnectionEffectBatch& output
) noexcept {
    std::scoped_lock lock(operationMutex_);
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    ScSessionEventV1 event{};
    if (!decode_rust_session_event(input, event)) return SC_INVALID_ARGUMENT;
    const auto status = sc_secure_connection_apply_session_v1(handle_, &event);
    return status == SC_OK ? drain(output) : status;
}

ScStatus RustSecureConnection::apply_raw(
    const ScSessionEventV1& event,
    RustSecureConnectionEffectBatch& output
) noexcept {
    std::scoped_lock lock(operationMutex_);
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    const auto status = sc_secure_connection_apply_session_v1(handle_, &event);
    return status == SC_OK ? drain(output) : status;
}

ScStatus RustSecureConnection::observe_record_version(
    std::uint16_t version,
    RustSecureConnectionEffectBatch& output
) noexcept {
    std::scoped_lock lock(operationMutex_);
    if (handle_ == nullptr || version == 0) return SC_INVALID_ARGUMENT;
    const auto status = sc_secure_connection_observe_record_version_v1(
        handle_, generation_, version);
    return status == SC_OK ? drain(output) : status;
}

ScStatus RustSecureConnection::record_material_prepared(
    std::uint64_t operation,
    const RustSecureRecordMaterial* material,
    RustSecureConnectionEffectBatch& output
) noexcept {
    std::scoped_lock lock(operationMutex_);
    if (handle_ == nullptr || operation == 0) return SC_INVALID_ARGUMENT;
    ScSecureRecordMaterialV1 value{};
    value.struct_size = sizeof(value);
    value.api_version = SC_API_VERSION_V1;
    value.generation = generation_;
    value.operation = operation;
    value.success = material == nullptr ? 0 : 1;
    if (material != nullptr) {
        std::copy(material->pairSecret.begin(), material->pairSecret.end(), value.pair_secret);
        std::copy(material->responderChallenge.begin(), material->responderChallenge.end(),
                  value.responder_challenge);
        std::copy(material->initiatorChallenge.begin(), material->initiatorChallenge.end(),
                  value.initiator_challenge);
    }
    const auto status = sc_secure_connection_record_material_prepared_v1(handle_, &value);
    std::fill(std::begin(value.pair_secret), std::end(value.pair_secret), std::uint8_t{0});
    std::fill(std::begin(value.responder_challenge), std::end(value.responder_challenge),
              std::uint8_t{0});
    std::fill(std::begin(value.initiator_challenge), std::end(value.initiator_challenge),
              std::uint8_t{0});
    return status == SC_OK ? drain(output) : status;
}

ScStatus RustSecureConnection::records_activated(
    std::uint64_t operation,
    bool success,
    RustSecureConnectionEffectBatch& output
) noexcept {
    std::scoped_lock lock(operationMutex_);
    if (handle_ == nullptr || operation == 0) return SC_INVALID_ARGUMENT;
    const auto status = sc_secure_connection_records_activated_v1(
        handle_, generation_, operation, success ? 1 : 0);
    return status == SC_OK ? drain(output) : status;
}

ScStatus RustSecureConnection::drain_pending(
    RustSecureConnectionEffectBatch& output
) noexcept {
    std::scoped_lock lock(operationMutex_);
    return drain(output);
}

ScStatus RustSecureConnection::snapshot(ScSecureConnectionSnapshotV1& output) const noexcept {
    std::scoped_lock lock(operationMutex_);
    output = {};
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    return sc_secure_connection_snapshot_v1(handle_, &output);
}

ScStatus RustSecureConnection::seal_frame(
    std::uint8_t channel,
    std::uint8_t flags,
    std::span<const std::uint8_t> payload,
    std::vector<std::uint8_t>& output
) noexcept {
    std::scoped_lock lock(operationMutex_);
    output.clear();
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    std::size_t needed = 0;
    auto status = sc_secure_connection_seal_frame_v1(
        handle_, channel, flags, payload.data(), payload.size(), nullptr, 0, &needed);
    if (status != SC_BUFFER_TOO_SMALL || needed < 6) return status;
    output.resize(needed);
    status = sc_secure_connection_seal_frame_v1(
        handle_, channel, flags, payload.data(), payload.size(),
        output.data(), output.size(), &needed);
    if (status != SC_OK || needed != output.size()) output.clear();
    return status;
}

ScStatus RustSecureConnection::push_stage(
    std::span<const std::uint8_t> bytes,
    RustSecureInboundFrame& output
) noexcept {
    std::scoped_lock lock(operationMutex_);
    output.zeroize();
    output.payload.clear();
    output.ingressStage = "owner";
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    output.ingressStage = "push";
    auto status = sc_secure_connection_push_v1(handle_, bytes.data(), bytes.size());
    if (status != SC_OK) return status;
    ScSecureInboundViewV1 view{};
    view.struct_size = sizeof(view);
    view.api_version = SC_API_VERSION_V1;
    output.ingressStage = "next";
    status = sc_secure_connection_next_inbound_v1(handle_, &view);
    if (status != SC_OK) return status;
    output.ingressStage = "view";
    if (view.generation == 0 || view.control_present > 1
        || (view.payload_length != 0 && view.payload == nullptr)) {
        return SC_INTERNAL_ERROR;
    }
    RustSecureInboundFrame frame{};
    frame.channel = view.channel;
    frame.flags = view.flags;
    frame.inboundGeneration = view.generation;
    if (view.payload_length != 0) {
        frame.payload.assign(view.payload, view.payload + view.payload_length);
    }
    if (view.control_present != 0) frame.control = view.control;
    output.ingressStage = "consume";
    status = sc_secure_connection_consume_inbound_v1(handle_, view.generation);
    if (status != SC_OK) {
        frame.zeroize();
        return status;
    }
    frame.ingressStage = "complete";
    output = std::move(frame);
    return SC_OK;
}

void RustSecureConnection::close() noexcept {
    std::scoped_lock lock(operationMutex_);
    if (handle_ == nullptr) return;
    static_cast<void>(sc_secure_connection_free_v1(handle_));
    handle_ = nullptr;
    generation_ = 0;
}

}  // namespace superconnect

extern "C" std::uint32_t sc_windows_secure_connection_active_marker_v1(void) { return 1; }
