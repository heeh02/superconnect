#pragma once

#ifdef _WIN32

#include "win/windows_source_runtime.hpp"

#include <atomic>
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
    void observe_encoder(WindowsSourceRuntimeEffects& effects) {
        auto encoder = std::make_shared<MfH264SourceEncoder>();
        effects.startEncoder = [this, encoder](
            const MfH264SourceEncoderConfig& config, std::uint64_t generation,
            MfH264SourceEncoder::OutputCallback output, MfH264SourceEncoder::TerminalCallback terminal
        ) {
            return encoder->start(config, generation,
                [this, output = std::move(output)](MfH264EncodedFrame frame) {
                    ++encoderOutput_;
                    if (frame.keyframe) ++keyframes_;
                    output(std::move(frame));
                }, std::move(terminal));
        };
        effects.submitEncoderFrame = [this, encoder](
            ID3D11Texture2D* texture, std::uint64_t id, std::int64_t timestamp,
            DXGI_MODE_ROTATION rotation
        ) {
            const bool accepted = encoder->submit_frame(texture, id, timestamp, rotation);
            if (accepted) ++encoderSubmitted_;
            else ++encoderRejected_;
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
               << " writerPeakPending=" << peakPending_.load();
    }

    bool drained() const noexcept { return drainFailures_ == 0; }

private:
    std::atomic<std::uint64_t> encoderSubmitted_{}, encoderRejected_{}, encoderOutput_{};
    std::atomic<std::uint64_t> drainFailures_{}, keyframeRequests_{}, keyframes_{};
    std::atomic<std::uint64_t> writerAccepted_{}, writerRejected_{}, writerCompleted_{};
    std::atomic<std::uint64_t> writerFailed_{}, peakPending_{};
};

}  // namespace superconnect::windows_android_lab

#endif
