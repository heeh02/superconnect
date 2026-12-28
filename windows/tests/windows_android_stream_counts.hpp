#pragma once

#ifdef _WIN32

#include "win/windows_source_runtime.hpp"

#include <atomic>
#include <chrono>
#include <cstdint>
#include <memory>
#include <ostream>
#include <utility>
#include <vector>

namespace superconnect::windows_android_lab {

// Owned-window lab only. These are monotonic observations of the native effects,
// not an atomic snapshot of the whole pipeline. The writer carries both video
// and control messages. A local write completion does not imply remote display.
class WindowStreamCounts {
public:
    void observe_pacing(const WindowsSourcePacing::Feedback& feedback) noexcept {
        ++pacingFeedback_;
        pacingPreviousRate_ = feedback.previousRate;
        pacingRate_ = feedback.currentRate;
        pacingDecision_ = feedback.decision;
        if (feedback.currentRate < feedback.previousRate) ++pacingReductions_;
        if (feedback.currentRate > feedback.previousRate) ++pacingIncreases_;
        if (feedback.pressure & WindowsSourcePacing::peerBehind) ++pacingPeerBehind_;
        if (feedback.pressure & WindowsSourcePacing::awaitingKeyframe) ++pacingAwaitingKeyframe_;
        if (feedback.pressure & WindowsSourcePacing::receiveSubmitGap) ++pacingReceiveSubmitGap_;
        if (feedback.pressure & WindowsSourcePacing::submitRenderGap) ++pacingSubmitRenderGap_;
    }

    void observe_encoder(WindowsSourceRuntimeEffects& effects) {
        auto encoder = std::make_shared<MfH264SourceEncoder>();
        effects.startEncoder = [this, encoder](
            const MfH264SourceEncoderConfig& config, std::uint64_t generation,
            MfH264SourceEncoder::OutputCallback output, MfH264SourceEncoder::TerminalCallback terminal
        ) {
            return encoder->start(config, generation,
                [this, output = std::move(output)](MfH264EncodedFrame frame) {
                    record_encoder_turnaround(frame.sourceFrameId);
                    ++encoderOutput_;
                    if (frame.keyframe) ++keyframes_;
                    output(std::move(frame));
                }, std::move(terminal));
        };
        effects.submitEncoderFrame = [this, encoder](
            ID3D11Texture2D* texture, std::uint64_t id, std::int64_t timestamp,
            DXGI_MODE_ROTATION rotation
        ) {
            // The runtime admits one raw frame until this output and its write complete.
            encoderSubmitAtUs_ = now_us();
            encoderPendingId_ = id;
            const bool accepted = encoder->submit_frame(texture, id, timestamp, rotation);
            if (accepted) ++encoderSubmitted_;
            else {
                encoderPendingId_ = 0;
                ++encoderRejected_;
            }
            return accepted;
        };
        effects.requestKeyframe = [this, encoder] {
            ++keyframeRequests_;
            return encoder->request_keyframe();
        };
        effects.stopEncoder = [this, encoder] {
            if (!encoder->stop_and_drain()) ++drainFailures_;
        };
    }

    void observe_writer(SourceSessionCallbacks& callbacks) {
        auto write = std::move(callbacks.write);
        callbacks.write = [this, write = std::move(write)](
            std::vector<std::uint8_t> bytes, SourceSessionCallbacks::WriteCompletion done
        ) {
            const bool accepted = write(std::move(bytes),
                [this, done = std::move(done)](bool success) {
                    if (success) ++writerCompleted_;
                    else ++writerFailed_;
                    if (done) done(success);
                });
            if (!accepted) ++writerRejected_;
            else {
                const auto total = ++writerAccepted_;
                const auto finished = writerCompleted_.load() + writerFailed_.load();
                // Admission and completion are issued on the one source owner.
                if (total > finished && total - finished > peakPending_) {
                    peakPending_ = total - finished;
                }
            }
            return accepted;
        };
    }

    void print(std::ostream& stream) const {
        stream << " encoderSubmitted=" << encoderSubmitted_.load()
               << " encoderRejected=" << encoderRejected_.load()
               << " encoderOutput=" << encoderOutput_.load()
               << " encoderDrainFailures=" << drainFailures_.load()
               << " keyframeRequests=" << keyframeRequests_.load()
               << " keyframes=" << keyframes_.load()
               << " writerAccepted=" << writerAccepted_.load()
               << " writerRejected=" << writerRejected_.load()
               << " writerCompleted=" << writerCompleted_.load()
               << " writerFailed=" << writerFailed_.load()
               << " writerPeakPending=" << peakPending_.load()
               << " pacingFeedback=" << pacingFeedback_.load()
               << " pacingPreviousRate=" << pacingPreviousRate_.load()
               << " pacingRate=" << pacingRate_.load()
               << " pacingDecision=" << decision_name(pacingDecision_.load())
               << " pacingReductions=" << pacingReductions_.load()
               << " pacingIncreases=" << pacingIncreases_.load()
               << " pacingPeerBehind=" << pacingPeerBehind_.load()
               << " pacingAwaitingKeyframe=" << pacingAwaitingKeyframe_.load()
               << " pacingReceiveSubmitGap=" << pacingReceiveSubmitGap_.load()
               << " pacingSubmitRenderGap=" << pacingSubmitRenderGap_.load()
               << " encoderTurnaroundSamples=" << encoderTurnaroundSamples_.load()
               << " encoderTurnaroundTotalUs=" << encoderTurnaroundTotalUs_.load()
               << " encoderTurnaroundMaxUs=" << encoderTurnaroundMaxUs_.load()
               << " encoderTurnaroundUnmatched=" << encoderTurnaroundUnmatched_.load();
    }

    bool drained() const noexcept { return drainFailures_ == 0; }

private:
    static std::int64_t now_us() noexcept {
        return std::chrono::duration_cast<std::chrono::microseconds>(
            std::chrono::steady_clock::now().time_since_epoch()).count();
    }

    void record_encoder_turnaround(std::uint64_t id) noexcept {
        const auto pending = encoderPendingId_.exchange(0);
        const auto started = encoderSubmitAtUs_.load();
        const auto elapsed = now_us() - started;
        if (pending != id || !pending || started <= 0 || elapsed < 0) {
            ++encoderTurnaroundUnmatched_;
            return;
        }
        // Includes queue, conversion, native transform and callback scheduling.
        // Cumulative totals support interval means; this is not GPU encode time.
        const auto duration = static_cast<std::uint64_t>(elapsed);
        ++encoderTurnaroundSamples_;
        encoderTurnaroundTotalUs_.fetch_add(duration);
        auto prior = encoderTurnaroundMaxUs_.load();
        while (duration > prior && !encoderTurnaroundMaxUs_.compare_exchange_weak(prior, duration)) {}
    }

    static const char* decision_name(WindowsSourcePacing::Decision decision) noexcept {
        using Decision = WindowsSourcePacing::Decision;
        switch (decision) {
        case Decision::ignored: return "ignored";
        case Decision::baseline: return "baseline";
        case Decision::accumulating: return "accumulating";
        case Decision::pressure: return "pressure";
        case Decision::healthy: return "healthy";
        case Decision::held: return "held";
        }
        return "unknown";
    }

    std::atomic<std::uint64_t> pacingFeedback_{}, pacingReductions_{}, pacingIncreases_{};
    std::atomic<std::uint64_t> pacingPeerBehind_{}, pacingAwaitingKeyframe_{};
    std::atomic<std::uint64_t> pacingReceiveSubmitGap_{}, pacingSubmitRenderGap_{};
    std::atomic<std::uint32_t> pacingPreviousRate_{}, pacingRate_{};
    std::atomic<WindowsSourcePacing::Decision> pacingDecision_{WindowsSourcePacing::Decision::ignored};
    std::atomic<std::int64_t> encoderSubmitAtUs_{};
    std::atomic<std::uint64_t> encoderPendingId_{}, encoderTurnaroundSamples_{};
    std::atomic<std::uint64_t> encoderTurnaroundTotalUs_{}, encoderTurnaroundMaxUs_{};
    std::atomic<std::uint64_t> encoderTurnaroundUnmatched_{};
    std::atomic<std::uint64_t> encoderSubmitted_{}, encoderRejected_{}, encoderOutput_{};
    std::atomic<std::uint64_t> drainFailures_{}, keyframeRequests_{}, keyframes_{};
    std::atomic<std::uint64_t> writerAccepted_{}, writerRejected_{}, writerCompleted_{};
    std::atomic<std::uint64_t> writerFailed_{}, peakPending_{};
};

}  // namespace superconnect::windows_android_lab

#endif
