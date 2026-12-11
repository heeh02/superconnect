#include "win/windows_video_pipeline.hpp"

#ifdef _WIN32

#include <objbase.h>

#include <limits>
#include <utility>

namespace superconnect {

WindowsVideoPipeline::WindowsVideoPipeline(
    HWND window,
    std::function<void()> requestKeyframe,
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
                if (value.generation != progressCallbackGeneration_.load()) return;
                const auto session = progressCallbackSession_.load();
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
                result = renderer_.present_texture(texture, subresource);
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
                result = renderer_.present_nv12(nv12);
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
                if (frames_.size() <= kMaxEncodedFrames) decoderPriming_ = false;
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
        if (stopped_) return;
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
        if (requestKeyframe_) requestKeyframe_();
    }
    if (queued) ready_.notify_one();
}

void WindowsVideoPipeline::resize() {
    // D3D objects are owned by the worker thread. A same-size reconfigure safely rebuilds the
    // swap-chain processor there instead of racing WM_SIZE against Present.
    std::scoped_lock lock(mutex_);
    if (stopped_) return;
    pendingResize_ = true;
    presentedGeometryGeneration_ = 0;
    ready_.notify_one();
}

void WindowsVideoPipeline::stop() {
    {
        std::scoped_lock lock(mutex_);
        if (stopped_) return;
        stopped_ = true;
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

void WindowsVideoPipeline::worker_loop(std::stop_token token) {
    const HRESULT com = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    const bool rendererReady = renderer_.initialize(window_);
    while (!token.stop_requested()) {
        std::optional<PendingConfiguration> config;
        std::optional<PendingRecovery> recovery;
        std::optional<EncodedFrame> frame;
        bool resize = false;
        {
            std::unique_lock lock(mutex_);
            ready_.wait(lock, token, [this] {
                return stopped_ || pendingConfig_.has_value() || pendingRecovery_.has_value()
                    || pendingResize_ || !frames_.empty();
            });
            if (token.stop_requested() || stopped_) break;
            if (pendingRecovery_) {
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
        if (recovery) {
            activeGeneration_ = recovery->sessionGeneration;
            activeProgressGeneration_ = recovery->progressGeneration;
            decoder_.reset();
            if (!rendererReady
                || !renderer_.configure(recovery->config.width, recovery->config.height)
                || !decoder_.configure(recovery->config, renderer_.device())) {
                {
                    std::scoped_lock lock(mutex_);
                    waitingForKeyframe_ = true;
                    clear_frames_locked();
                }
                progress_.fatal(
                    activeProgressGeneration_, ReceiverMediaFatalReason::decoder
                );
                publish_progress_feedback(activeProgressGeneration_);
            }
            continue;
        }
        if (resize) {
            renderer_.resize();
            continue;
        }
        if (config) {
            activeGeneration_ = config->generation;
            activeProgressGeneration_ = config->progressGeneration;
            if (!rendererReady
                || !renderer_.configure(config->value.width, config->value.height)) {
                {
                    std::scoped_lock lock(mutex_);
                    waitingForKeyframe_ = true;
                    clear_frames_locked();
                }
                progress_.fatal(
                    activeProgressGeneration_, ReceiverMediaFatalReason::renderer
                );
                publish_progress_feedback(activeProgressGeneration_);
            } else if (!decoder_.configure(config->value, renderer_.device())) {
                {
                    std::scoped_lock lock(mutex_);
                    waitingForKeyframe_ = true;
                    clear_frames_locked();
                }
                progress_.fatal(
                    activeProgressGeneration_, ReceiverMediaFatalReason::decoder
                );
                publish_progress_feedback(activeProgressGeneration_);
            }
            continue;
        }
        if (frame && frame->generation == activeGeneration_
            && frame->progressGeneration == activeProgressGeneration_
            && frame->sourceFrameId != 0
            && !decoder_.submit(
                frame->bytes,
                frame->keyframe,
                DecoderFrameFact{
                    .sessionGeneration = frame->generation,
                    .generation = frame->progressGeneration,
                    .sourceFrameId = frame->sourceFrameId,
                    .anchor = frame->keyframe,
                    .streamEpoch = frame->streamEpoch,
                    .recoveryId = frame->recoveryId,
                }
            )) {
            {
                std::scoped_lock lock(mutex_);
                waitingForKeyframe_ = true;
                clear_frames_locked();
            }
            const auto snapshot = progress_.snapshot();
            const bool fatal = snapshot
                && snapshot->session_generation == activeProgressGeneration_
                && snapshot->phase == SC_RECEIVER_PROGRESS_PHASE_FATAL;
            if (!fatal) {
                progress_.recovery_started(activeProgressGeneration_);
                publish_progress_feedback(activeProgressGeneration_);
                if (requestKeyframe_) requestKeyframe_();
            }
        } else if (frame && frame->generation == activeGeneration_
                   && frame->progressGeneration == activeProgressGeneration_
                   && frame->sourceFrameId == 0) {
            // Legacy peers remain decodable, but without a trustworthy source
            // identity they cannot claim receiver-progress stages.
            static_cast<void>(decoder_.submit(
                frame->bytes,
                frame->keyframe,
                DecoderFrameFact{
                    .sessionGeneration = frame->generation,
                    .generation = frame->progressGeneration,
                    .anchor = frame->keyframe,
                    .streamEpoch = frame->streamEpoch,
                }
            ));
        }
    }
    decoder_.reset();
    renderer_.reset();
    if (SUCCEEDED(com)) CoUninitialize();
}

}  // namespace superconnect

#endif
