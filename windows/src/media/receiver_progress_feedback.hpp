#pragma once

#include "superconnect_receiver_progress.h"

#include <cstdint>
#include <functional>
#include <mutex>
#include <optional>
#include <string>

namespace superconnect {

enum class ReceiverProgressFeedbackResult : std::uint8_t {
    sent,
    throttled,
    inactive,
    staleGeneration,
    invalidSnapshot,
    fatalReset,
    sendFailed,
};

struct ReceiverProgressFeedbackCallbacks {
    /// The caller must enqueue one reliable CONTROL frame and return quickly. A
    /// false result drops only this replaceable telemetry sample; media state is
    /// deliberately unaffected.
    std::function<bool(std::string)> sendReliableControl;
};

/// Projects the existing ScReceiverProgress snapshot into the canonical Rust
/// receiver_progress wire codec. This is a thread-safe publication boundary,
/// not another media state machine.
class ReceiverProgressFeedbackPublisher final {
public:
    using Clock = std::function<std::uint64_t()>;

    explicit ReceiverProgressFeedbackPublisher(
        ReceiverProgressFeedbackCallbacks callbacks,
        Clock clock = {}
    ) noexcept;

    ReceiverProgressFeedbackPublisher(const ReceiverProgressFeedbackPublisher&) = delete;
    ReceiverProgressFeedbackPublisher& operator=(
        const ReceiverProgressFeedbackPublisher&
    ) = delete;

    [[nodiscard]] bool begin(std::uint64_t sessionGeneration) noexcept;
    void disconnect(std::uint64_t sessionGeneration) noexcept;
    [[nodiscard]] ReceiverProgressFeedbackResult publish(
        std::uint64_t sessionGeneration,
        std::uint64_t decoderGeneration,
        const ScReceiverProgressSnapshotV1& snapshot,
        bool awaitingKeyframe
    );

private:
    static constexpr std::uint64_t kPublishIntervalMs = 1'000;
    static constexpr std::uint64_t kMaxExactJsonInteger = 9'007'199'254'740'991ULL;

    [[nodiscard]] static bool exact_json_integer(std::uint64_t value) noexcept;
    [[nodiscard]] static bool valid_snapshot(
        std::uint64_t decoderGeneration,
        const ScReceiverProgressSnapshotV1& snapshot
    ) noexcept;
    [[nodiscard]] static std::optional<std::string> encode(
        std::uint32_t sessionGeneration,
        std::uint64_t decoderGeneration,
        const ScReceiverProgressSnapshotV1& snapshot,
        bool awaitingKeyframe
    );
    [[nodiscard]] std::uint64_t now_ms() const noexcept;

    ReceiverProgressFeedbackCallbacks callbacks_;
    Clock clock_;
    mutable std::mutex mutex_;
    std::uint32_t sessionGeneration_ = 0;
    std::uint64_t decoderGeneration_ = 0;
    std::uint64_t rejectedDecoderGeneration_ = 0;
    std::uint64_t lastAttemptAtMs_ = 0;
};

}  // namespace superconnect
