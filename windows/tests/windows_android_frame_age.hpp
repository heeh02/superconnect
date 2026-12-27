#pragma once

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstddef>
#include <ostream>

namespace superconnect::windows_android_lab {

// Both timestamps use the same steady clock on the source. Timing begins when
// the owned WGC texture reaches the source callback, after capture and copy.
// Feedback includes RenderCalled, report coalescing, the return trip and sender
// dispatch. It cannot establish physical presentation or one-way network latency.
// The owner serializes access. Each reported frame contributes at most once.
class WindowFrameAge {
public:
    void remember(std::uint64_t id, std::int64_t captureUs) noexcept {
        stamps_[id % stamps_.size()] = {id, captureUs};
    }

    void feedback(std::uint64_t id, std::int64_t receivedUs, WindowFrameAge* interval) noexcept {
        if (!id || id <= last_) return;
        last_ = id;
        const auto& stamp = stamps_[id % stamps_.size()];
        if (stamp.id != id || stamp.time <= 0 || receivedUs < stamp.time) {
            ++unmatched_;
            if (interval) ++interval->unmatched_;
            return;
        }
        const auto us = static_cast<std::uint64_t>(receivedUs - stamp.time);
        record(us);
        if (interval) interval->record(us);
    }

    void record(std::uint64_t us) noexcept {
        const auto ms = (us + 999) / 1000;
        ++buckets_[(std::min<std::uint64_t>)(ms, buckets_.size() - 1)];
        maximumUs_ = (std::max)(maximumUs_, us);
        ++samples_;
    }

    std::uint64_t percentile(unsigned percent) const noexcept {
        if (!samples_) return 0;
        const auto rank = (samples_ * percent + 99) / 100;
        std::uint64_t cumulative = 0;
        for (std::size_t i = 0; i + 1 < buckets_.size(); ++i) {
            cumulative += buckets_[i];
            if (cumulative >= rank) return i;
        }
        // The overflow bucket cannot establish a more precise ceiling.
        return (maximumUs_ + 999) / 1000;
    }

    void print(std::ostream& stream) const {
        stream << " callbackToFeedbackSamples=" << samples_ << " unmatched=" << unmatched_
               << " p50CeilMs=" << percentile(50) << " p95CeilMs=" << percentile(95)
               << " p99CeilMs=" << percentile(99) << " maxUs=" << maximumUs_;
    }

private:
    struct Stamp { std::uint64_t id; std::int64_t time; };
    std::array<Stamp, 2048> stamps_{};
    std::array<std::uint32_t, 15001> buckets_{};
    std::uint64_t last_ = 0, samples_ = 0, unmatched_ = 0, maximumUs_ = 0;
};

}  // namespace superconnect::windows_android_lab
