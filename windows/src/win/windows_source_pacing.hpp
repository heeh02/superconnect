#pragma once

#include "superconnect_receiver_progress.h"
#include <algorithm>
#include <array>
#include <chrono>
#include <cstdint>

namespace superconnect {

// Rate-limit raw frame admission only. Never drop a predictive frame after
// encoding. A quiet desktop does not accumulate a budget for a future burst.
class WindowsSourcePacing final {
public:
    using Clock = std::chrono::steady_clock;
    using Time = Clock::time_point;

    enum class Decision : std::uint8_t { ignored, baseline, accumulating, pressure, healthy, held };
    enum Pressure : std::uint32_t {
        peerBehind = 1U, awaitingKeyframe = 2U, receiveSubmitGap = 4U, submitRenderGap = 8U
    };
    struct Feedback final {
        std::uint32_t previousRate = 0, currentRate = 0;
        Decision decision = Decision::ignored;
        std::uint32_t pressure = 0;
        std::uint64_t received = 0, submitted = 0, rendered = 0;
    };

    void reset(std::uint32_t rate = 0) noexcept {
        maximum_ = current_ = rate;
        last_ = {};
        writeIndex_ = 0;
        queuedIds_ = {};
        prior_ = {};
        healthy_ = 0;
    }

    [[nodiscard]] std::uint32_t rate() const noexcept { return current_; }

    [[nodiscard]] Time next() const noexcept {
        if (!current_ || last_ == Time{}) return {};
        return last_ + std::chrono::nanoseconds(1'000'000'000 / current_);
    }

    void admitted(Time now) noexcept {
        // Keep a small amount of timer overshoot out of the next deadline.
        // Anchoring every tick at its wake-up time can skip a compositor
        // refresh whenever a 60 Hz frame arrives a few microseconds early.
        // Never bank a missed period, or repay more than 1/8 of a period.
        const auto target = next();
        const auto period = target - last_;
        if (!current_ || last_ == Time{}
            || now < target || now - target >= period) {
            last_ = now;
            return;
        }
        const auto limit = std::chrono::duration_cast<Clock::duration>(std::chrono::milliseconds(2));
        last_ = (std::max)(target, now - (std::min)(limit, period / 8));
    }

    void queued(std::uint64_t sourceFrameId) noexcept {
        queuedIds_[writeIndex_] = sourceFrameId;
        writeIndex_ = (writeIndex_ + 1) % queuedIds_.size();
    }

    Feedback observe(const ScReceiverProgressWireV1& progress) noexcept {
        Feedback feedback{current_, current_};
        if (!maximum_ || !progress.session_generation || !progress.decoder_generation) return feedback;
        if (prior_.session_generation && prior_.session_generation != progress.session_generation)
            return feedback;
        if (progress.decoder_generation < prior_.decoder_generation) return feedback;
        const auto& n = progress.stage_counts;
        const auto& old = prior_.stage_counts;
        if (n[0] < n[1] || n[1] < n[2] || n[2] < n[3]) return feedback;
        if (progress.decoder_generation != prior_.decoder_generation) {
            prior_ = progress;
            healthy_ = 0;
            feedback.decision = Decision::baseline;
            return feedback;
        }
        for (std::size_t i = 0; i < SC_RECEIVER_PROGRESS_TRANSITION_COUNT; ++i) {
            if (n[i] < old[i]) return feedback;
        }
        const auto received = feedback.received = n[0] - old[0];
        const auto submitted = feedback.submitted = n[1] - old[1];
        const auto rendered = feedback.rendered = n[3] - old[3];
        if (received == 0) return feedback;
        // Android publishes roughly once per second. Linux can report a single
        // frame every 100 ms. Keep the baseline until a comparable batch has
        // accumulated, including submissions that arrive between receives.
        const bool congested = behind(progress.latest_source_frame_ids[0]);
        if (!congested && received < 3 && !progress.awaiting_keyframe
            && (submitted < received || rendered < received)) {
            feedback.decision = Decision::accumulating;
            return feedback;
        }
        prior_ = progress;
        // Compare deltas because past drops remain in cumulative counts.
        feedback.pressure = (congested ? peerBehind : 0U)
            | (progress.awaiting_keyframe != 0 ? awaitingKeyframe : 0U)
            | (received > submitted && received - submitted > 2 ? receiveSubmitGap : 0U)
            | (submitted > rendered && submitted - rendered > 4 ? submitRenderGap : 0U);
        if (feedback.pressure) {
            feedback.decision = Decision::pressure;
            const auto floor = (std::min)(maximum_, 10U);
            current_ = (std::max)(floor, current_ - current_ / 4 - (current_ % 4 != 0));
            healthy_ = 0;
        } else if (submitted > 0 && rendered > 0
                   && submitted >= received - 1 && rendered >= received - 1) {
            feedback.decision = Decision::healthy;
            // Require twelve healthy frames and at least four distinct reports.
            healthy_ += static_cast<unsigned>((std::min)(received, std::uint64_t{3}));
            if (healthy_ >= 12) {
                current_ += (std::min)(maximum_ - current_, 2U);
                healthy_ = 0;
            }
        } else {
            feedback.decision = Decision::held;
            healthy_ = 0;
        }
        feedback.currentRate = current_;
        return feedback;
    }

private:
    // A completed socket write can still be waiting in the TCP receive buffer.
    // Compare the latest complete peer frame with queued frame IDs. Capture IDs
    // can jump, and the peer's clock is deliberately never consulted.
    [[nodiscard]] bool behind(std::uint32_t completeId) const noexcept {
        if (!completeId) return false;
        const std::size_t budget = (std::clamp)(current_ / 7, 4U, 30U);
        const auto position = (writeIndex_ + queuedIds_.size() - 1 - budget) % queuedIds_.size();
        return queuedIds_[position] > completeId;
    }

    std::array<std::uint64_t, 32> queuedIds_{};
    std::size_t writeIndex_ = 0;
    std::uint32_t maximum_ = 0;
    std::uint32_t current_ = 0;
    unsigned healthy_ = 0;
    Time last_{};
    ScReceiverProgressWireV1 prior_{};
};

}  // namespace superconnect
