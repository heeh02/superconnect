#pragma once

#include "core/rust_receiver_progress.hpp"

#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>

namespace superconnect {

enum class ReceiverMediaProgressPhase : std::uint8_t {
    awaitingAnchor = SC_RECEIVER_PROGRESS_PHASE_AWAITING_ANCHOR,
    active = SC_RECEIVER_PROGRESS_PHASE_ACTIVE,
    recovering = SC_RECEIVER_PROGRESS_PHASE_RECOVERING,
    fatal = SC_RECEIVER_PROGRESS_PHASE_FATAL,
};

enum class ReceiverMediaBottleneck : std::uint8_t {
    none = SC_RECEIVER_PROGRESS_BOTTLENECK_NONE,
    awaitingAnchor = SC_RECEIVER_PROGRESS_BOTTLENECK_AWAITING_ANCHOR,
    decoderSubmit = SC_RECEIVER_PROGRESS_BOTTLENECK_DECODER_SUBMIT,
    decoderOutput = SC_RECEIVER_PROGRESS_BOTTLENECK_DECODER_OUTPUT,
    renderCalled = SC_RECEIVER_PROGRESS_BOTTLENECK_RENDER_CALLED,
    presented = SC_RECEIVER_PROGRESS_BOTTLENECK_PRESENTED,
    fatal = SC_RECEIVER_PROGRESS_BOTTLENECK_FATAL,
};

enum class ReceiverMediaFatalReason : std::uint8_t {
    none = 0,
    decoder = SC_RECEIVER_PROGRESS_FATAL_DECODER,
    renderer = SC_RECEIVER_PROGRESS_FATAL_RENDERER,
    surface = SC_RECEIVER_PROGRESS_FATAL_SURFACE,
    internal = SC_RECEIVER_PROGRESS_FATAL_INTERNAL,
};

struct ReceiverProgressProjection {
    ReceiverMediaProgressPhase phase = ReceiverMediaProgressPhase::awaitingAnchor;
    ReceiverMediaBottleneck bottleneck = ReceiverMediaBottleneck::awaitingAnchor;
    ReceiverMediaFatalReason fatalReason = ReceiverMediaFatalReason::none;
    std::uint64_t generation = 0;
    std::uint64_t revision = 0;
    std::uint64_t bottleneckSourceFrameId = 0;
};

struct ReceiverProgressDriverCallbacks {
    std::function<void(const ReceiverProgressProjection&)> projectionChanged;
};

/// Thread-safe serial owner for exactly one Rust progress handle. Platform
/// callbacks supply observed facts; the driver owns phase, stale-generation
/// rejection and bottleneck projection. Callbacks carry revisions so a UI can
/// reject out-of-order cross-thread delivery.
class ReceiverProgressDriver final {
public:
    using Clock = std::function<std::uint64_t()>;

    explicit ReceiverProgressDriver(
        ReceiverProgressDriverCallbacks callbacks = {},
        Clock clock = {}
    ) noexcept;
    ~ReceiverProgressDriver();

    ReceiverProgressDriver(const ReceiverProgressDriver&) = delete;
    ReceiverProgressDriver& operator=(const ReceiverProgressDriver&) = delete;

    [[nodiscard]] bool available() const noexcept;
    [[nodiscard]] bool begin(std::uint64_t generation);
    void receiver_complete(std::uint64_t generation, std::uint64_t sourceFrameId, bool anchor);
    void decoder_submit(std::uint64_t generation, std::uint64_t sourceFrameId);
    void decoder_output(std::uint64_t generation, std::uint64_t sourceFrameId);
    void render_called(std::uint64_t generation, std::uint64_t sourceFrameId);
    /// Ends this platform's observable chain after RenderCalled without
    /// asserting panel presentation. The core rejects earlier termination.
    void observation_ended(std::uint64_t generation, std::uint64_t sourceFrameId);
    /// Reserved for a future DXGI presentation callback that proves the same
    /// sourceFrameId reached scan-out. A successful Present call is insufficient.
    void presented(std::uint64_t generation, std::uint64_t sourceFrameId);
    void recovery_started(std::uint64_t generation);
    void fatal(std::uint64_t generation, ReceiverMediaFatalReason reason);
    [[nodiscard]] std::optional<ScReceiverProgressSnapshotV1> snapshot() const;
    void close() noexcept;

private:
    struct Publication {
        ReceiverProgressProjection value;
        std::function<void(const ReceiverProgressProjection&)> callback;
    };

    void stage(
        std::uint32_t type,
        std::uint64_t generation,
        std::uint64_t sourceFrameId,
        bool anchor = false
    );
    void lifecycle(
        std::uint32_t type,
        std::uint64_t generation,
        ReceiverMediaFatalReason reason = ReceiverMediaFatalReason::internal
    );
    [[nodiscard]] std::optional<Publication> apply_locked(
        const RustReceiverProgressEvent& event
    );
    [[nodiscard]] std::optional<Publication> projection_locked(bool force);
    [[nodiscard]] std::uint64_t now_locked() const noexcept;
    void fail_closed_locked(std::uint64_t generation) noexcept;
    static void publish(std::optional<Publication> publication);

    ReceiverProgressDriverCallbacks callbacks_;
    Clock clock_;
    mutable std::mutex mutex_;
    std::unique_ptr<RustReceiverProgress> core_;
    std::optional<ReceiverProgressProjection> lastProjection_;
    std::uint64_t generation_ = 0;
    std::uint64_t revision_ = 0;
    bool failedClosed_ = false;
};

}  // namespace superconnect
