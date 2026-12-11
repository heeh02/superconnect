#pragma once

#include "superconnect_control_envelope.h"
#include "superconnect_media_recovery.h"

#include <cstdint>
#include <optional>
#include <string>

namespace superconnect {

struct ReceiverMediaRecoveryIdentity {
    std::uint64_t streamGeneration = 0;
    std::uint64_t recoveryId = 0;
    std::uint64_t sourceFrameId = 0;

    [[nodiscard]] bool valid() const noexcept;
    friend bool operator==(const ReceiverMediaRecoveryIdentity&, const ReceiverMediaRecoveryIdentity&)
        = default;
};

enum class ReceiverMediaRecoveryStage : std::uint8_t {
    decoderAccepted = 1,
    decoderOutput = 2,
};

enum class ReceiverMediaRecoveryArmResult : std::uint8_t {
    armed,
    ignored,
    rejected,
};

struct ReceiverMediaRecoveryFrameFact {
    std::uint64_t decoderGeneration = 0;
    std::uint64_t streamGeneration = 0;
    std::uint64_t recoveryId = 0;
    std::uint64_t sourceFrameId = 0;
    bool anchor = false;
};

[[nodiscard]] std::optional<ReceiverMediaRecoveryIdentity> receiver_recovery_anchor(
    const ScControlEnvelopeV1& envelope
) noexcept;

[[nodiscard]] std::optional<std::string> receiver_recovery_control(
    ReceiverMediaRecoveryStage stage,
    const ReceiverMediaRecoveryIdentity& identity
);

/// Minimal native fence for one received recovery anchor. Rust owns the recovery reducer on the
/// source; Windows only retains the exact peer identity until native decoder callbacks report it.
class ReceiverRecoveryTracker {
public:
    [[nodiscard]] ReceiverMediaRecoveryArmResult arm(
        const ReceiverMediaRecoveryIdentity& identity,
        std::uint64_t decoderGeneration
    ) noexcept;
    [[nodiscard]] bool awaiting_anchor() const noexcept;
    [[nodiscard]] std::optional<std::uint64_t> admit(
        std::uint64_t decoderGeneration,
        std::uint64_t streamGeneration,
        std::uint64_t sourceFrameId,
        bool anchor
    ) const noexcept;
    [[nodiscard]] std::optional<ReceiverMediaRecoveryIdentity> advance(
        ReceiverMediaRecoveryStage stage,
        const ReceiverMediaRecoveryFrameFact& fact
    ) noexcept;
    void reset() noexcept;

private:
    enum class Stage : std::uint8_t {
        awaitingDecoderAcceptance,
        awaitingDecoderOutput,
        completed,
    };

    std::optional<ReceiverMediaRecoveryIdentity> identity_;
    std::uint64_t decoderGeneration_ = 0;
    Stage stage_ = Stage::awaitingDecoderAcceptance;
};

}  // namespace superconnect
