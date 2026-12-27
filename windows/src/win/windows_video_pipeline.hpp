#pragma once

#ifdef _WIN32

#include "core/receiver_session.hpp"
#include "media/receiver_progress_driver.hpp"
#include "win/d3d11_video_renderer.hpp"
#include "win/mf_video_decoder.hpp"
#include "win/windows_video_buffer_wipe.hpp"

#include <condition_variable>
#include <atomic>
#include <cstdint>
#include <deque>
#include <functional>
#include <mutex>
#include <optional>
#include <thread>
#include <vector>

namespace superconnect {

/// Bounded encoded-video worker. Network receive never waits for decode/present. If decode falls
/// behind, the dependency chain is discarded, P frames are ignored until the next IDR, and a reliable
/// keyframe request is emitted.
class WindowsVideoPipeline {
public:
    using RecoveryStageCallback = std::function<void(
        std::uint64_t sessionGeneration,
        const ReceiverMediaRecoveryIdentity&,
        ReceiverMediaRecoveryStage
    )>;

    WindowsVideoPipeline(
        HWND window,
        std::function<void(std::uint64_t)> requestKeyframe,
        std::function<void(
            std::uint64_t sessionGeneration,
            const ReceiverProgressProjection&
        )> onProgress,
        std::function<void(
            std::uint64_t sessionGeneration,
            const ScReceiverProgressSnapshotV1&
        )> onInspectorSnapshot,
        std::function<void(
            std::uint64_t sessionGeneration,
            std::uint64_t decoderGeneration,
            const ScReceiverProgressSnapshotV1&,
            bool awaitingKeyframe
        )> onProgressFeedback,
        RecoveryStageCallback onRecoveryStage,
        std::function<void(std::uint64_t generation, bool zeroCopy)> onOutputPath,
        ReceiverProgressDriver::Clock progressClock = {}
    );
    ~WindowsVideoPipeline();

    void configure(std::uint64_t generation, VideoConfig config);
    [[nodiscard]] ReceiverMediaRecoveryArmResult begin_media_recovery(
        std::uint64_t sessionGeneration,
        const ReceiverMediaRecoveryIdentity& identity
    );
    void submit(
        std::uint64_t generation,
        std::vector<std::uint8_t> frame,
        bool keyframe,
        std::uint64_t sourceFrameId,
        std::uint64_t streamEpoch
    );
    void resize();
    // Fence decoded output before the UI publishes a closed session. Native
    // decoder/GPU destruction remains on the worker; a stale close cannot
    // cancel a replacement session and late configuration cannot revive it.
    [[nodiscard]] bool end_session(std::uint64_t generation);
    void stop();
    [[nodiscard]] bool input_geometry_current(std::uint64_t session, int width, int height);
    [[nodiscard]] std::uint64_t input_geometry_revision(std::uint64_t session, int width, int height);

private:
    struct EncodedFrame {
        std::uint64_t generation = 0;
        std::uint64_t progressGeneration = 0;
        std::uint64_t sourceFrameId = 0;
        std::uint64_t streamEpoch = 0;
        std::uint64_t recoveryId = 0;
        std::vector<std::uint8_t> bytes;
        bool keyframe = false;
    };

    struct PendingConfiguration {
        std::uint64_t generation = 0;
        std::uint64_t progressGeneration = 0;
        VideoConfig value;
    };

    struct PendingRecovery {
        std::uint64_t sessionGeneration = 0;
        std::uint64_t progressGeneration = 0;
        VideoConfig config;
    };

    void worker_loop(std::stop_token token);
    [[nodiscard]] bool fail_current_media(std::uint64_t session, std::uint64_t progress);
    void publish_progress_feedback(std::uint64_t decoderGeneration);
    [[nodiscard]] bool current_decoder_fact(const DecoderFrameFact& fact) const noexcept;
    void advance_media_recovery(
        ReceiverMediaRecoveryStage stage,
        const DecoderFrameFact& fact
    );
    void clear_frames_locked() noexcept {
        for (auto& frame : frames_) windows_video_wipe_bytes(frame.bytes);
        frames_.clear();
        queuedEncodedBytes_ = 0;
        decoderPriming_ = true;
    }

    HWND window_;
    std::function<void(std::uint64_t)> requestKeyframe_;
    std::function<void(std::uint64_t, const ReceiverProgressProjection&)> onProgress_;
    std::function<void(std::uint64_t, const ScReceiverProgressSnapshotV1&)>
        onInspectorSnapshot_;
    std::function<void(
        std::uint64_t,
        std::uint64_t,
        const ScReceiverProgressSnapshotV1&,
        bool
    )> onProgressFeedback_;
    RecoveryStageCallback onRecoveryStage_;
    std::function<void(std::uint64_t, bool)> onOutputPath_;
    ReceiverProgressDriver progress_;
    D3D11VideoRenderer renderer_;
    MfVideoDecoder decoder_;
    std::jthread worker_;
    std::mutex mutex_;
    std::condition_variable_any ready_;
    std::optional<PendingConfiguration> pendingConfig_;
    std::optional<PendingRecovery> pendingRecovery_;
    std::optional<VideoConfig> requestedConfig_;
    std::deque<EncodedFrame> frames_;
    std::size_t queuedEncodedBytes_ = 0;
    bool waitingForKeyframe_ = true;
    bool decoderPriming_ = true;
    bool pendingResize_ = false;
    bool pendingReset_ = false;
    std::uint64_t presentedGeometryGeneration_ = 0;
    int presentedClientWidth_ = 0;
    int presentedClientHeight_ = 0;
    bool stopped_ = false;
    std::uint64_t requestedGeneration_ = 0;
    std::uint64_t lastEndedSession_ = 0;
    std::uint64_t requestedProgressGeneration_ = 0;
    std::uint64_t activeGeneration_ = 0;
    std::uint64_t activeProgressGeneration_ = 0;
    std::uint64_t nextProgressGeneration_ = 0;
    ReceiverRecoveryTracker recoveryTracker_;
    std::atomic<std::uint64_t> progressCallbackGeneration_{0};
    std::atomic<std::uint64_t> progressCallbackSession_{0};
    static constexpr std::size_t kMaxEncodedFrames = 4;
    // A native decoder can legitimately withhold its first output for about half a second.
    // Retain one bounded 30 fps dependency chain while priming, then return to four-frame latency.
    static constexpr std::size_t kMaxPrimingEncodedFrames = 32;
    static constexpr std::size_t kMaxEncodedBytes = 32U * 1024U * 1024U;
};

}  // namespace superconnect

#endif
