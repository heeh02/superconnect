#include "win/windows_video_pipeline.hpp"

#ifdef _WIN32

#include <objbase.h>

#include <limits>
#include <utility>

namespace superconnect {

WindowsVideoPipeline::WindowsVideoPipeline(
    HWND window,
    std::function<void(std::uint64_t)> requestKeyframe,
    std::function<void(std::uint64_t, const ReceiverProgressProjection&)> onProgress,
    std::function<void(
        std::uint64_t,
        const ScReceiverProgressSnapshotV1&
    )> onInspectorSnapshot,
    std::function<void(
        std::uint64_t,
        std::uint64_t,
        const ScReceiverProgressSnapshotV1&,
        bool
    )> onProgressFeedback,
    RecoveryStageCallback onRecoveryStage,
    std::function<void(std::uint64_t, bool)> onOutputPath,
    ReceiverProgressDriver::Clock progressClock
) : window_(window),
    requestKeyframe_(std::move(requestKeyframe)),
    onProgress_(std::move(onProgress)),
    onInspectorSnapshot_(std::move(onInspectorSnapshot)),
    onProgressFeedback_(std::move(onProgressFeedback)),
    onRecoveryStage_(std::move(onRecoveryStage)),
    onOutputPath_(std::move(onOutputPath)),
    progress_(
        ReceiverProgressDriverCallbacks{
            .projectionChanged = [this](const ReceiverProgressProjection& value) {
                std::uint64_t session = 0;
                {
                    std::scoped_lock lock(mutex_);
                    if (stopped_ || value.generation != requestedProgressGeneration_) return;
                    session = requestedGeneration_;
                }
                if (session != 0 && onProgress_) onProgress_(session, value);
                const auto snapshot = progress_.snapshot();
                if (session != 0 && snapshot
                    && snapshot->session_generation == value.generation
                    && onInspectorSnapshot_) {
                    onInspectorSnapshot_(session, *snapshot);
                }
            },
        },
        std::move(progressClock)
    ),
    decoder_(
        [this](ID3D11Texture2D* texture, UINT subresource, const DecoderFrameFact& fact) {
            D3DRenderSubmission result;
            {
                std::scoped_lock lock(mutex_);
                if (!current_decoder_fact(fact)) return true;
                result = renderer_.present_texture(texture, subresource, fact.nominalRange);
                if (result.presentedClientWidth > 0 && !pendingResize_) {
                    presentedGeometryGeneration_ = fact.generation;
                    presentedClientWidth_ = result.presentedClientWidth;
                    presentedClientHeight_ = result.presentedClientHeight;
                }
            }
            if (!current_decoder_fact(fact)) return true;
            if (result.renderSubmitted) {
                progress_.render_called(fact.generation, fact.sourceFrameId);
                if (!result.surfaceAccepted) {
                    progress_.fatal(fact.generation, ReceiverMediaFatalReason::surface);
                } else {
                    progress_.observation_ended(fact.generation, fact.sourceFrameId);
                }
                publish_progress_feedback(fact.generation);
            }
            return result.surfaceAccepted;
        },
        [this](std::vector<std::uint8_t> nv12, const DecoderFrameFact& fact) {
            D3DRenderSubmission result;
            {
                std::scoped_lock lock(mutex_);
                if (!current_decoder_fact(fact)) return true;
                result = renderer_.present_nv12(nv12, fact.nominalRange);
                if (result.presentedClientWidth > 0 && !pendingResize_) {
                    presentedGeometryGeneration_ = fact.generation;
                    presentedClientWidth_ = result.presentedClientWidth;
                    presentedClientHeight_ = result.presentedClientHeight;
                }
            }
            if (!current_decoder_fact(fact)) return true;
            if (result.renderSubmitted) {
                progress_.render_called(fact.generation, fact.sourceFrameId);
                if (!result.surfaceAccepted) {
                    progress_.fatal(fact.generation, ReceiverMediaFatalReason::surface);
                } else {
                    progress_.observation_ended(fact.generation, fact.sourceFrameId);
                }
                publish_progress_feedback(fact.generation);
            } else {
                progress_.fatal(fact.generation, ReceiverMediaFatalReason::renderer);
                publish_progress_feedback(fact.generation);
            }
            return result.surfaceAccepted;
        },
        [this](const DecoderFrameFact& fact) {
            if (!current_decoder_fact(fact)) return;
            progress_.decoder_submit(fact.generation, fact.sourceFrameId);
            advance_media_recovery(ReceiverMediaRecoveryStage::decoderAccepted, fact);
        },
        [this](const DecoderFrameFact& fact) {
            if (!current_decoder_fact(fact)) return;
            {
                std::scoped_lock lock(mutex_);
                if (current_decoder_fact(fact) && frames_.size() <= kMaxEncodedFrames)
                    decoderPriming_ = false;
            }
            progress_.decoder_output(fact.generation, fact.sourceFrameId);
            advance_media_recovery(ReceiverMediaRecoveryStage::decoderOutput, fact);
        },
        [this](bool zeroCopy, const DecoderFrameFact& fact) {
            if (current_decoder_fact(fact) && onOutputPath_) {
                onOutputPath_(fact.sessionGeneration, zeroCopy);
            }
        }
    ) {
    worker_ = std::jthread([this](std::stop_token token) { worker_loop(token); });
}

WindowsVideoPipeline::~WindowsVideoPipeline() {
    stop();
}

void WindowsVideoPipeline::configure(std::uint64_t generation, VideoConfig config) {
    if (generation == 0) return;
    std::uint64_t progressGeneration = 0;
    {
        std::scoped_lock lock(mutex_);
        if (stopped_ || generation == 0 || generation <= lastEndedSession_
            || generation < requestedGeneration_) return;
        if (nextProgressGeneration_ == std::numeric_limits<std::uint64_t>::max()) return;
        progressGeneration = ++nextProgressGeneration_;
        requestedGeneration_ = generation;
        requestedProgressGeneration_ = progressGeneration;
        requestedConfig_ = config;
        progressCallbackSession_ = generation;
        progressCallbackGeneration_ = progressGeneration;
        pendingConfig_ = PendingConfiguration{
            generation, progressGeneration, std::move(config)
        };
        clear_frames_locked();
        waitingForKeyframe_ = true;
        pendingRecovery_.reset();
        recoveryTracker_.reset();
    }
    if (!progress_.begin(progressGeneration)) {
        std::scoped_lock lock(mutex_);
        if (requestedGeneration_ == generation
            && requestedProgressGeneration_ == progressGeneration) {
            pendingConfig_.reset();
            clear_frames_locked();
            waitingForKeyframe_ = true;
        }
        return;
    }
    ready_.notify_one();
}

ReceiverMediaRecoveryArmResult WindowsVideoPipeline::begin_media_recovery(
    std::uint64_t sessionGeneration,
    const ReceiverMediaRecoveryIdentity& identity
) {
    std::uint64_t progressGeneration = 0;
    {
        std::scoped_lock lock(mutex_);
        if (stopped_ || sessionGeneration == 0 || sessionGeneration != requestedGeneration_
            || !requestedConfig_
            || nextProgressGeneration_ == std::numeric_limits<std::uint64_t>::max()) {
            return ReceiverMediaRecoveryArmResult::rejected;
        }
        progressGeneration = ++nextProgressGeneration_;
        const auto armed = recoveryTracker_.arm(identity, progressGeneration);
        if (armed != ReceiverMediaRecoveryArmResult::armed) return armed;
        requestedProgressGeneration_ = progressGeneration;
        progressCallbackSession_ = sessionGeneration;
        progressCallbackGeneration_ = progressGeneration;
        pendingConfig_.reset();
        pendingRecovery_ = PendingRecovery{
            sessionGeneration, progressGeneration, *requestedConfig_
        };
        clear_frames_locked();
        waitingForKeyframe_ = true;
    }
    if (!progress_.begin(progressGeneration)) {
        std::scoped_lock lock(mutex_);
        if (requestedGeneration_ == sessionGeneration
            && requestedProgressGeneration_ == progressGeneration) {
            pendingRecovery_.reset();
            recoveryTracker_.reset();
        }
        return ReceiverMediaRecoveryArmResult::rejected;
    }
    progress_.recovery_started(progressGeneration);
    publish_progress_feedback(progressGeneration);
    ready_.notify_one();
    return ReceiverMediaRecoveryArmResult::armed;
}

void WindowsVideoPipeline::submit(
    std::uint64_t generation,
    std::vector<std::uint8_t> frame,
    bool keyframe,
    std::uint64_t sourceFrameId,
    std::uint64_t streamEpoch
) {
    WindowsVideoScopedByteWipe inputFrameWipe(&frame);
    if (generation == 0) return;
    bool request = false;
    bool queued = false;
    std::uint64_t progressGeneration = 0;
    std::uint64_t recoveryId = 0;
    {
        std::scoped_lock lock(mutex_);
        if (stopped_ || generation != requestedGeneration_) return;
        progressGeneration = requestedProgressGeneration_;
        if (waitingForKeyframe_ && recoveryTracker_.awaiting_anchor()) {
            const auto admitted = recoveryTracker_.admit(
                progressGeneration, streamEpoch, sourceFrameId, keyframe
            );
            if (!admitted) return;
            recoveryId = *admitted;
        }
    }
    if (sourceFrameId != 0) {
        progress_.receiver_complete(progressGeneration, sourceFrameId, keyframe);
    }
    {
        std::scoped_lock lock(mutex_);
        if (stopped_) return;
        if (generation != requestedGeneration_
            || progressGeneration != requestedProgressGeneration_) return;
        if (waitingForKeyframe_ && !keyframe) return;
        const auto frameBytes = frame.size();
        const auto maxFrames = decoderPriming_
            ? kMaxPrimingEncodedFrames : kMaxEncodedFrames;
        const bool bytesFull = queuedEncodedBytes_ > kMaxEncodedBytes
            || frameBytes > kMaxEncodedBytes - queuedEncodedBytes_;
        if (frames_.size() >= maxFrames || bytesFull) {
            clear_frames_locked();
            waitingForKeyframe_ = true;
            request = !keyframe;
        }
        if (keyframe) {
            waitingForKeyframe_ = false;
            frames_.push_back({
                .generation = generation,
                .progressGeneration = progressGeneration,
                .sourceFrameId = sourceFrameId,
                .streamEpoch = streamEpoch,
                .recoveryId = recoveryId,
                .bytes = std::move(frame),
                .keyframe = true,
            });
            queuedEncodedBytes_ += frameBytes;
            queued = true;
        } else if (!waitingForKeyframe_) {
            frames_.push_back({
                .generation = generation,
                .progressGeneration = progressGeneration,
                .sourceFrameId = sourceFrameId,
                .streamEpoch = streamEpoch,
                .bytes = std::move(frame),
            });
            queuedEncodedBytes_ += frameBytes;
            queued = true;
        }
    }
    if (request) {
        progress_.recovery_started(progressGeneration);
        publish_progress_feedback(progressGeneration);
        if (requestKeyframe_) requestKeyframe_(generation);
    }
    if (queued) ready_.notify_one();
}

void WindowsVideoPipeline::resize() {
    // D3D objects are owned by the worker thread. A same-size reconfigure safely rebuilds the
    // swap-chain processor there instead of racing WM_SIZE against Present.
    std::scoped_lock lock(mutex_);
    if (stopped_ || requestedGeneration_ == 0) return;
    pendingResize_ = true;
    presentedGeometryGeneration_ = 0;
    ready_.notify_one();
}

bool WindowsVideoPipeline::end_session(std::uint64_t generation) {
    {
        std::scoped_lock lock(mutex_);
        if (stopped_ || generation == 0 || requestedGeneration_ != generation) return false;
        // The same mutex guards the final check immediately before Present.
        // On return, no further decoded output from this session may render.
        progressCallbackGeneration_ = 0;
        progressCallbackSession_ = 0;
        lastEndedSession_ = generation;
        requestedGeneration_ = 0;
        requestedProgressGeneration_ = 0;
        clear_frames_locked();
        pendingConfig_.reset();
        pendingRecovery_.reset();
        requestedConfig_.reset();
        recoveryTracker_.reset();
        waitingForKeyframe_ = true;
        pendingResize_ = false;
        presentedGeometryGeneration_ = 0;
        presentedClientWidth_ = 0;
        presentedClientHeight_ = 0;
        pendingReset_ = true;
    }
    ready_.notify_one();
    return true;
}

void WindowsVideoPipeline::stop() {
    {
        std::scoped_lock lock(mutex_);
        if (stopped_) return;
        stopped_ = true;
        progressCallbackGeneration_ = 0;
        progressCallbackSession_ = 0;
        requestedGeneration_ = 0;
        requestedProgressGeneration_ = 0;
        pendingReset_ = false;
        pendingResize_ = false;
        presentedGeometryGeneration_ = 0;
        clear_frames_locked();
        pendingConfig_.reset();
        pendingRecovery_.reset();
        requestedConfig_.reset();
        recoveryTracker_.reset();
    }
    worker_.request_stop();
    ready_.notify_all();
    if (worker_.joinable()) worker_.join();
    decoder_.reset();
    renderer_.reset();
    activeGeneration_ = 0;
    activeProgressGeneration_ = 0;
    progress_.close();
}

bool WindowsVideoPipeline::current_decoder_fact(
    const DecoderFrameFact& fact
) const noexcept {
    return fact.sessionGeneration != 0
        && fact.sessionGeneration == progressCallbackSession_.load()
        && fact.generation != 0
        && fact.generation == progressCallbackGeneration_.load();
}

void WindowsVideoPipeline::advance_media_recovery(
    ReceiverMediaRecoveryStage stage,
    const DecoderFrameFact& fact
) {
    std::optional<ReceiverMediaRecoveryIdentity> effect;
    {
        std::scoped_lock lock(mutex_);
        if (!current_decoder_fact(fact)) return;
        effect = recoveryTracker_.advance(stage, {
            fact.generation, fact.streamEpoch, fact.recoveryId,
            fact.sourceFrameId, fact.anchor,
        });
    }
    if (effect && onRecoveryStage_) {
        onRecoveryStage_(fact.sessionGeneration, *effect, stage);
    }
}

void WindowsVideoPipeline::publish_progress_feedback(
    std::uint64_t decoderGeneration
) {
    if (!onProgressFeedback_ || decoderGeneration == 0
        || decoderGeneration != progressCallbackGeneration_.load()) {
        return;
    }
    const auto sessionGeneration = progressCallbackSession_.load();
    const auto snapshot = progress_.snapshot();
    if (sessionGeneration == 0 || !snapshot
        || snapshot->session_generation != decoderGeneration) {
        return;
    }
    bool awaitingKeyframe = true;
    {
        std::scoped_lock lock(mutex_);
        if (stopped_ || requestedGeneration_ != sessionGeneration
            || requestedProgressGeneration_ != decoderGeneration) {
            return;
        }
        awaitingKeyframe = waitingForKeyframe_;
    }
    onProgressFeedback_(
        sessionGeneration, decoderGeneration, *snapshot, awaitingKeyframe
    );
}


}  // namespace superconnect

#endif
