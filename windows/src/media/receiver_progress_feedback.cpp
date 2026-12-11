#include "media/receiver_progress_feedback.hpp"

#include <chrono>
#include <limits>
#include <optional>
#include <utility>

namespace superconnect {
namespace {

std::uint64_t steady_milliseconds() noexcept {
    const auto value = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now().time_since_epoch()
    ).count();
    return value <= 0 ? 1U : static_cast<std::uint64_t>(value);
}

}  // namespace

ReceiverProgressFeedbackPublisher::ReceiverProgressFeedbackPublisher(
    ReceiverProgressFeedbackCallbacks callbacks,
    Clock clock
) noexcept : callbacks_(std::move(callbacks)), clock_(std::move(clock)) {
    if (!clock_) clock_ = steady_milliseconds;
}

bool ReceiverProgressFeedbackPublisher::begin(
    std::uint64_t sessionGeneration
) noexcept {
    if (sessionGeneration == 0
        || sessionGeneration > std::numeric_limits<std::uint32_t>::max()
        || !callbacks_.sendReliableControl) {
        return false;
    }
    std::scoped_lock lock(mutex_);
    if (sessionGeneration_ != 0 && sessionGeneration <= sessionGeneration_) return false;
    sessionGeneration_ = static_cast<std::uint32_t>(sessionGeneration);
    decoderGeneration_ = 0;
    rejectedDecoderGeneration_ = 0;
    lastAttemptAtMs_ = 0;
    return true;
}

void ReceiverProgressFeedbackPublisher::disconnect(
    std::uint64_t sessionGeneration
) noexcept {
    std::scoped_lock lock(mutex_);
    if (sessionGeneration == 0 || sessionGeneration != sessionGeneration_) return;
    sessionGeneration_ = 0;
    decoderGeneration_ = 0;
    rejectedDecoderGeneration_ = 0;
    lastAttemptAtMs_ = 0;
}

ReceiverProgressFeedbackResult ReceiverProgressFeedbackPublisher::publish(
    std::uint64_t sessionGeneration,
    std::uint64_t decoderGeneration,
    const ScReceiverProgressSnapshotV1& snapshot,
    bool awaitingKeyframe
) {
    std::function<bool(std::string)> sender;
    std::string json;
    {
        std::scoped_lock lock(mutex_);
        if (sessionGeneration_ == 0) return ReceiverProgressFeedbackResult::inactive;
        if (sessionGeneration == 0 || sessionGeneration != sessionGeneration_) {
            return ReceiverProgressFeedbackResult::staleGeneration;
        }
        if (!valid_snapshot(decoderGeneration, snapshot)) {
            return ReceiverProgressFeedbackResult::invalidSnapshot;
        }
        if ((decoderGeneration_ != 0 && decoderGeneration < decoderGeneration_)
            || decoderGeneration <= rejectedDecoderGeneration_) {
            return ReceiverProgressFeedbackResult::staleGeneration;
        }
        if (snapshot.phase == SC_RECEIVER_PROGRESS_PHASE_FATAL) {
            rejectedDecoderGeneration_ = decoderGeneration;
            decoderGeneration_ = 0;
            lastAttemptAtMs_ = 0;
            return ReceiverProgressFeedbackResult::fatalReset;
        }
        if (snapshot.phase != SC_RECEIVER_PROGRESS_PHASE_AWAITING_ANCHOR
            && snapshot.phase != SC_RECEIVER_PROGRESS_PHASE_ACTIVE
            && snapshot.phase != SC_RECEIVER_PROGRESS_PHASE_RECOVERING) {
            return ReceiverProgressFeedbackResult::invalidSnapshot;
        }
        if (decoderGeneration_ != decoderGeneration) {
            decoderGeneration_ = decoderGeneration;
            lastAttemptAtMs_ = 0;
        }
        const auto now = now_ms();
        if (now == 0 || (lastAttemptAtMs_ != 0 && now < lastAttemptAtMs_)) {
            return ReceiverProgressFeedbackResult::invalidSnapshot;
        }
        if (lastAttemptAtMs_ != 0 && now - lastAttemptAtMs_ < kPublishIntervalMs) {
            return ReceiverProgressFeedbackResult::throttled;
        }
        // Record the attempt before leaving the lock. A failed socket enqueue
        // therefore cannot turn frame callbacks into a retry storm.
        lastAttemptAtMs_ = now;
        auto encoded = encode(
            sessionGeneration_, decoderGeneration, snapshot, awaitingKeyframe
        );
        if (!encoded) return ReceiverProgressFeedbackResult::invalidSnapshot;
        json = std::move(*encoded);
        sender = callbacks_.sendReliableControl;
    }
    return sender(std::move(json))
        ? ReceiverProgressFeedbackResult::sent
        : ReceiverProgressFeedbackResult::sendFailed;
}

bool ReceiverProgressFeedbackPublisher::exact_json_integer(
    std::uint64_t value
) noexcept {
    return value <= kMaxExactJsonInteger;
}

bool ReceiverProgressFeedbackPublisher::valid_snapshot(
    std::uint64_t decoderGeneration,
    const ScReceiverProgressSnapshotV1& snapshot
) noexcept {
    if (snapshot.api_version != SC_API_VERSION_V1
        || snapshot.struct_size != sizeof(ScReceiverProgressSnapshotV1)
        || decoderGeneration == 0
        || snapshot.session_generation != decoderGeneration
        || !exact_json_integer(decoderGeneration)) {
        return false;
    }
    for (std::size_t index = 0; index < 4; ++index) {
        if (!exact_json_integer(snapshot.stage_counts[index])
            || snapshot.latest_source_frame_ids[index]
                > std::numeric_limits<std::uint32_t>::max()) {
            return false;
        }
    }
    return true;
}

std::optional<std::string> ReceiverProgressFeedbackPublisher::encode(
    std::uint32_t sessionGeneration,
    std::uint64_t decoderGeneration,
    const ScReceiverProgressSnapshotV1& snapshot,
    bool awaitingKeyframe
) {
    const ScReceiverProgressWireV1 value{
        .struct_size = sizeof(ScReceiverProgressWireV1),
        .api_version = SC_API_VERSION_V1,
        .session_generation = sessionGeneration,
        .awaiting_keyframe = awaitingKeyframe ? 1U : 0U,
        .decoder_generation = decoderGeneration,
        .stage_counts = {
            snapshot.stage_counts[0], snapshot.stage_counts[1],
            snapshot.stage_counts[2], snapshot.stage_counts[3],
        },
        .latest_source_frame_ids = {
            static_cast<std::uint32_t>(snapshot.latest_source_frame_ids[0]),
            static_cast<std::uint32_t>(snapshot.latest_source_frame_ids[1]),
            static_cast<std::uint32_t>(snapshot.latest_source_frame_ids[2]),
            static_cast<std::uint32_t>(snapshot.latest_source_frame_ids[3]),
        },
    };
    std::size_t needed = 0;
    if (sc_receiver_progress_wire_encode_v1(&value, nullptr, 0, &needed)
            != SC_BUFFER_TOO_SMALL || needed == 0) {
        return std::nullopt;
    }
    std::string output(needed, '\0');
    std::size_t written = 0;
    if (sc_receiver_progress_wire_encode_v1(
            &value, reinterpret_cast<std::uint8_t*>(output.data()), output.size(), &written
        ) != SC_OK || written != output.size()) {
        return std::nullopt;
    }
    return output;
}

std::uint64_t ReceiverProgressFeedbackPublisher::now_ms() const noexcept {
    try {
        return clock_ ? clock_() : 0;
    } catch (...) {
        return 0;
    }
}

}  // namespace superconnect
