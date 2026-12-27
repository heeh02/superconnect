#include "win/windows_video_pipeline.hpp"

#ifdef _WIN32
#include <objbase.h>
#include <utility>

namespace superconnect {

bool WindowsVideoPipeline::fail_current_media(std::uint64_t session, std::uint64_t progress) {
    std::scoped_lock lock(mutex_);
    if (stopped_ || session == 0 || session != requestedGeneration_
        || progress != requestedProgressGeneration_) return false;
    waitingForKeyframe_ = true;
    clear_frames_locked();
    return true;
}

void WindowsVideoPipeline::worker_loop(std::stop_token token) {
    const HRESULT com = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    bool rendererReady = false;
    const auto discard_output = [&] {
        decoder_.reset();
        renderer_.reset();
        rendererReady = false;
        activeGeneration_ = 0;
        activeProgressGeneration_ = 0;
        // Repaint only after the old swap chain is gone. The UI owns the
        // waiting/error page; no old frame may cover it after this wake.
        if (window_ && IsWindow(window_)) InvalidateRect(window_, nullptr, TRUE);
    };
    const auto current = [&](std::uint64_t session, std::uint64_t progress) {
        return current_decoder_fact(DecoderFrameFact{
            .sessionGeneration = session, .generation = progress,
        });
    };
    while (!token.stop_requested()) {
        std::optional<PendingConfiguration> config;
        std::optional<PendingRecovery> recovery;
        std::optional<EncodedFrame> frame;
        bool resize = false;
        bool reset = false;
        {
            std::unique_lock lock(mutex_);
            ready_.wait(lock, token, [this] {
                return stopped_ || pendingReset_ || pendingConfig_.has_value()
                    || pendingRecovery_.has_value() || pendingResize_ || !frames_.empty();
            });
            if (token.stop_requested() || stopped_) break;
            if (pendingReset_) {
                pendingReset_ = false;
                reset = true;
            } else if (pendingRecovery_) {
                recovery = std::move(pendingRecovery_);
                pendingRecovery_.reset();
            } else if (pendingConfig_) {
                config = std::move(pendingConfig_);
                pendingConfig_.reset();
            } else if (pendingResize_) {
                pendingResize_ = false;
                resize = true;
            } else if (!frames_.empty()) {
                frame = std::move(frames_.front());
                frames_.pop_front();
                queuedEncodedBytes_ -= frame->bytes.size();
            }
        }
        WindowsVideoScopedByteWipe poppedFrameWipe(frame ? &frame->bytes : nullptr);
        if (reset) {
            discard_output();
            continue;
        }
        if (config || recovery) {
            const auto session = config ? config->generation : recovery->sessionGeneration;
            const auto progress = config ? config->progressGeneration : recovery->progressGeneration;
            const auto& value = config ? config->value : recovery->config;
            if (!current(session, progress)) continue;
            activeGeneration_ = session;
            activeProgressGeneration_ = progress;
            if (recovery) decoder_.reset();
            if (!rendererReady && SUCCEEDED(com)) rendererReady = renderer_.initialize(window_);
            auto failure = ReceiverMediaFatalReason::none;
            if (!rendererReady || !renderer_.configure(value.width, value.height)) {
                failure = ReceiverMediaFatalReason::renderer;
            } else if (!decoder_.configure(value, renderer_.device())) {
                failure = ReceiverMediaFatalReason::decoder;
            }
            // A native call can finish after EOF or a replacement config. It
            // must not clear or fail the replacement's bounded frame queue.
            if (!current(session, progress)) {
                discard_output();
            } else if (failure != ReceiverMediaFatalReason::none
                       && fail_current_media(session, progress)) {
                progress_.fatal(progress, failure);
                publish_progress_feedback(progress);
            }
            continue;
        }
        if (resize) {
            renderer_.resize();
            continue;
        }
        if (!frame || frame->generation != activeGeneration_
            || frame->progressGeneration != activeProgressGeneration_
            || !current(frame->generation, frame->progressGeneration)) continue;
        const auto fact = DecoderFrameFact{
            .sessionGeneration = frame->generation,
            .generation = frame->progressGeneration,
            .sourceFrameId = frame->sourceFrameId,
            .anchor = frame->keyframe,
            .streamEpoch = frame->streamEpoch,
            .recoveryId = frame->recoveryId,
        };
        const bool accepted = decoder_.submit(frame->bytes, frame->keyframe, fact);
        // Legacy frames remain decodable but have no trustworthy progress id.
        if (!accepted && frame->sourceFrameId != 0
            && fail_current_media(frame->generation, frame->progressGeneration)) {
            const auto snapshot = progress_.snapshot();
            const bool fatal = snapshot
                && snapshot->session_generation == frame->progressGeneration
                && snapshot->phase == SC_RECEIVER_PROGRESS_PHASE_FATAL;
            if (!fatal) {
                progress_.recovery_started(frame->progressGeneration);
                publish_progress_feedback(frame->progressGeneration);
                if (current_decoder_fact(fact) && requestKeyframe_)
                    requestKeyframe_(frame->generation);
            }
        }
    }
    discard_output();
    if (SUCCEEDED(com)) CoUninitialize();
}

} // namespace superconnect
#endif
