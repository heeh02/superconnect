#include "core/receiver_media_recovery.hpp"
#include "core/receiver_session.hpp"

#include <array>

namespace superconnect {
namespace {

bool recovery_identity_is_newer(
    const ReceiverMediaRecoveryIdentity& candidate,
    const ReceiverMediaRecoveryIdentity& latest
) noexcept {
    if (candidate.streamGeneration != latest.streamGeneration) {
        return candidate.streamGeneration > latest.streamGeneration;
    }
    if (candidate.recoveryId != latest.recoveryId) {
        return candidate.recoveryId > latest.recoveryId;
    }
    return candidate.sourceFrameId > latest.sourceFrameId;
}

}  // namespace

bool ReceiverMediaRecoveryIdentity::valid() const noexcept {
    return streamGeneration != 0 && recoveryId != 0 && sourceFrameId != 0;
}

std::optional<ReceiverMediaRecoveryIdentity> receiver_recovery_anchor(
    const ScControlEnvelopeV1& envelope
) noexcept {
    constexpr std::uint32_t required = SC_CONTROL_ENVELOPE_FIELD_GENERATION_V1
        | SC_CONTROL_ENVELOPE_FIELD_OPERATION_V1
        | SC_CONTROL_ENVELOPE_FIELD_VALUE0_V1;
    const ReceiverMediaRecoveryIdentity identity{
        envelope.generation, envelope.operation, envelope.value0
    };
    return envelope.kind == SC_CONTROL_KIND_RECOVERY_ANCHOR_V1
            && envelope.presence == required && identity.valid()
        ? std::optional(identity) : std::nullopt;
}

std::optional<std::string> receiver_recovery_control(
    ReceiverMediaRecoveryStage stage,
    const ReceiverMediaRecoveryIdentity& identity
) {
    if (!identity.valid()) return std::nullopt;
    ScMediaRecoveryWireV1 value{};
    value.struct_size = sizeof(value);
    value.api_version = SC_API_VERSION_V1;
    value.message_type = stage == ReceiverMediaRecoveryStage::decoderAccepted
        ? SC_MEDIA_RECOVERY_WIRE_ACCEPTED : SC_MEDIA_RECOVERY_WIRE_OUTPUT;
    value.generation = identity.streamGeneration;
    value.recovery_id = identity.recoveryId;
    value.source_frame_id = identity.sourceFrameId;
    std::size_t needed = 0;
    if (sc_media_recovery_wire_encode_v1(&value, nullptr, 0, &needed)
            != SC_BUFFER_TOO_SMALL || needed == 0 || needed > 512) {
        return std::nullopt;
    }
    std::array<std::uint8_t, 512> output{};
    const auto capacity = needed;
    if (sc_media_recovery_wire_encode_v1(
            &value, output.data(), capacity, &needed) != SC_OK
        || needed != capacity) {
        return std::nullopt;
    }
    return std::string(reinterpret_cast<const char*>(output.data()), needed);
}

ReceiverMediaRecoveryArmResult ReceiverRecoveryTracker::arm(
    const ReceiverMediaRecoveryIdentity& identity,
    std::uint64_t decoderGeneration
) noexcept {
    if (!identity.valid() || decoderGeneration == 0) {
        return ReceiverMediaRecoveryArmResult::rejected;
    }
    if (identity_ && !recovery_identity_is_newer(identity, *identity_)) {
        return ReceiverMediaRecoveryArmResult::ignored;
    }
    identity_ = identity;
    decoderGeneration_ = decoderGeneration;
    stage_ = Stage::awaitingDecoderAcceptance;
    return ReceiverMediaRecoveryArmResult::armed;
}

bool ReceiverRecoveryTracker::awaiting_anchor() const noexcept {
    return identity_.has_value() && stage_ != Stage::completed;
}

std::optional<std::uint64_t> ReceiverRecoveryTracker::admit(
    std::uint64_t decoderGeneration,
    std::uint64_t streamGeneration,
    std::uint64_t sourceFrameId,
    bool anchor
) const noexcept {
    if (!identity_ || stage_ != Stage::awaitingDecoderAcceptance || !anchor
        || decoderGeneration != decoderGeneration_
        || streamGeneration != identity_->streamGeneration
        || sourceFrameId != identity_->sourceFrameId) {
        return std::nullopt;
    }
    return identity_->recoveryId;
}

std::optional<ReceiverMediaRecoveryIdentity> ReceiverRecoveryTracker::advance(
    ReceiverMediaRecoveryStage stage,
    const ReceiverMediaRecoveryFrameFact& fact
) noexcept {
    if (!identity_ || !fact.anchor || fact.decoderGeneration != decoderGeneration_
        || fact.streamGeneration != identity_->streamGeneration
        || fact.recoveryId != identity_->recoveryId
        || fact.sourceFrameId != identity_->sourceFrameId) {
        return std::nullopt;
    }
    if (stage == ReceiverMediaRecoveryStage::decoderAccepted) {
        if (stage_ != Stage::awaitingDecoderAcceptance) return std::nullopt;
        stage_ = Stage::awaitingDecoderOutput;
        return identity_;
    }
    if (stage != ReceiverMediaRecoveryStage::decoderOutput
        || stage_ != Stage::awaitingDecoderOutput) {
        return std::nullopt;
    }
    stage_ = Stage::completed;
    return identity_;
}

void ReceiverRecoveryTracker::reset() noexcept {
    identity_.reset();
    decoderGeneration_ = 0;
    stage_ = Stage::awaitingDecoderAcceptance;
}

void ReceiverSession::handle_recovery_anchor(const ScControlEnvelopeV1& envelope) {
    const auto identity = receiver_recovery_anchor(envelope);
    if (!identity) {
        fail_transport("invalid recovery_anchor");
        return;
    }
    if (state() != ReceiverSessionState::ready) {
        if (callbacks_.onLog) callbacks_.onLog("ignored recovery_anchor before Ready");
        return;
    }
    auto result = ReceiverMediaRecoveryArmResult::rejected;
    try {
        if (callbacks_.onRecoveryAnchor) result = callbacks_.onRecoveryAnchor(*identity);
    } catch (...) {
        result = ReceiverMediaRecoveryArmResult::rejected;
    }
    if (result == ReceiverMediaRecoveryArmResult::rejected) {
        fail_transport("receiver media recovery owner unavailable");
    }
}

bool ReceiverSession::complete_media_recovery(
    const ReceiverMediaRecoveryIdentity& identity,
    ReceiverMediaRecoveryStage stage
) {
    if (!identity.valid() || state() != ReceiverSessionState::ready) return false;
    const auto control = receiver_recovery_control(stage, identity);
    // Called from a decoder worker. Only the serial network owner may
    // transition the reducer or release the admission on a failed write.
    return control && send_control(*control, true);
}

}  // namespace superconnect
