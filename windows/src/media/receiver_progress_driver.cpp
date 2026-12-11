#include "media/receiver_progress_driver.hpp"

#include <chrono>
#include <utility>

namespace superconnect {
namespace {

std::uint64_t steady_microseconds() noexcept {
    const auto value = std::chrono::duration_cast<std::chrono::microseconds>(
        std::chrono::steady_clock::now().time_since_epoch()
    ).count();
    return value <= 0 ? 1U : static_cast<std::uint64_t>(value);
}

}  // namespace

ReceiverProgressDriver::ReceiverProgressDriver(
    ReceiverProgressDriverCallbacks callbacks,
    Clock clock
) noexcept : callbacks_(std::move(callbacks)), clock_(std::move(clock)) {
    if (!clock_) clock_ = steady_microseconds;
}

ReceiverProgressDriver::~ReceiverProgressDriver() {
    close();
}

bool ReceiverProgressDriver::available() const noexcept {
    std::scoped_lock lock(mutex_);
    return !failedClosed_ && sc_windows_receiver_progress_active_marker_v1() == 1;
}

bool ReceiverProgressDriver::begin(std::uint64_t generation) {
    std::optional<Publication> publication;
    bool succeeded = false;
    {
        std::scoped_lock lock(mutex_);
        if (failedClosed_ || generation == 0 || generation <= generation_
            || sc_windows_receiver_progress_active_marker_v1() != 1) {
            return false;
        }
        const auto now = now_locked();
        if (!core_) {
            core_ = std::make_unique<RustReceiverProgress>(
                SC_RECEIVER_PROGRESS_MAX_TRACKED_FRAMES, generation, now
            );
            if (!core_->available()) {
                fail_closed_locked(generation);
                publication = projection_locked(true);
            } else {
                generation_ = generation;
                publication = projection_locked(true);
            }
        } else {
            RustReceiverProgressEvent event{
                .type = SC_RECEIVER_PROGRESS_EVENT_RESET,
                .generation = generation,
                .observedAtUs = now,
            };
            publication = apply_locked(event);
            if (!failedClosed_) generation_ = generation;
        }
        succeeded = !failedClosed_;
    }
    publish(std::move(publication));
    return succeeded;
}

void ReceiverProgressDriver::receiver_complete(
    std::uint64_t generation,
    std::uint64_t sourceFrameId,
    bool anchor
) {
    stage(SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE, generation, sourceFrameId, anchor);
}

void ReceiverProgressDriver::decoder_submit(
    std::uint64_t generation,
    std::uint64_t sourceFrameId
) {
    stage(SC_RECEIVER_PROGRESS_EVENT_DECODER_SUBMIT, generation, sourceFrameId);
}

void ReceiverProgressDriver::decoder_output(
    std::uint64_t generation,
    std::uint64_t sourceFrameId
) {
    stage(SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT, generation, sourceFrameId);
}

void ReceiverProgressDriver::render_called(
    std::uint64_t generation,
    std::uint64_t sourceFrameId
) {
    stage(SC_RECEIVER_PROGRESS_EVENT_RENDER_CALLED, generation, sourceFrameId);
}

void ReceiverProgressDriver::observation_ended(
    std::uint64_t generation,
    std::uint64_t sourceFrameId
) {
    stage(SC_RECEIVER_PROGRESS_EVENT_OBSERVATION_ENDED, generation, sourceFrameId);
}

void ReceiverProgressDriver::presented(
    std::uint64_t generation,
    std::uint64_t sourceFrameId
) {
    stage(SC_RECEIVER_PROGRESS_EVENT_PRESENTED, generation, sourceFrameId);
}

void ReceiverProgressDriver::recovery_started(std::uint64_t generation) {
    lifecycle(SC_RECEIVER_PROGRESS_EVENT_RECOVERY_STARTED, generation);
}

void ReceiverProgressDriver::fatal(
    std::uint64_t generation,
    ReceiverMediaFatalReason reason
) {
    lifecycle(SC_RECEIVER_PROGRESS_EVENT_FATAL, generation, reason);
}

std::optional<ScReceiverProgressSnapshotV1> ReceiverProgressDriver::snapshot() const {
    std::scoped_lock lock(mutex_);
    if (!core_ || failedClosed_) return std::nullopt;
    ScReceiverProgressSnapshotV1 value{};
    if (core_->snapshot(now_locked(), value) != SC_OK) return std::nullopt;
    return value;
}

void ReceiverProgressDriver::close() noexcept {
    std::scoped_lock lock(mutex_);
    if (core_) core_->close();
    core_.reset();
    lastProjection_.reset();
    generation_ = 0;
}

void ReceiverProgressDriver::stage(
    std::uint32_t type,
    std::uint64_t generation,
    std::uint64_t sourceFrameId,
    bool anchor
) {
    if (generation == 0 || sourceFrameId == 0) return;
    std::optional<Publication> publication;
    {
        std::scoped_lock lock(mutex_);
        if (!core_ || failedClosed_) return;
        publication = apply_locked({
            .type = type,
            .anchor = anchor,
            .generation = generation,
            .sourceFrameId = sourceFrameId,
            .observedAtUs = now_locked(),
        });
    }
    publish(std::move(publication));
}

void ReceiverProgressDriver::lifecycle(
    std::uint32_t type,
    std::uint64_t generation,
    ReceiverMediaFatalReason reason
) {
    if (generation == 0) return;
    std::optional<Publication> publication;
    {
        std::scoped_lock lock(mutex_);
        if (!core_ || failedClosed_) return;
        publication = apply_locked({
            .type = type,
            .fatalReason = type == SC_RECEIVER_PROGRESS_EVENT_FATAL
                ? static_cast<std::uint32_t>(reason) : 0U,
            .generation = generation,
            .observedAtUs = now_locked(),
        });
    }
    publish(std::move(publication));
}

std::optional<ReceiverProgressDriver::Publication> ReceiverProgressDriver::apply_locked(
    const RustReceiverProgressEvent& event
) {
    ScReceiverProgressEffectV1 effect{};
    if (core_->apply(event, effect) != SC_OK) {
        fail_closed_locked(event.generation);
        return projection_locked(true);
    }
    return projection_locked(false);
}

std::optional<ReceiverProgressDriver::Publication>
ReceiverProgressDriver::projection_locked(bool force) {
    ReceiverProgressProjection next;
    if (failedClosed_) {
        next.phase = ReceiverMediaProgressPhase::fatal;
        next.bottleneck = ReceiverMediaBottleneck::fatal;
        next.fatalReason = ReceiverMediaFatalReason::internal;
        next.generation = generation_;
    } else {
        ScReceiverProgressSnapshotV1 snapshot{};
        if (!core_ || core_->snapshot(now_locked(), snapshot) != SC_OK) {
            fail_closed_locked(generation_);
            next.phase = ReceiverMediaProgressPhase::fatal;
            next.bottleneck = ReceiverMediaBottleneck::fatal;
            next.fatalReason = ReceiverMediaFatalReason::internal;
            next.generation = generation_;
        } else {
            next.phase = static_cast<ReceiverMediaProgressPhase>(snapshot.phase);
            next.bottleneck = static_cast<ReceiverMediaBottleneck>(snapshot.bottleneck_stage);
            next.fatalReason = snapshot.fatal_reason == 0
                ? ReceiverMediaFatalReason::none
                : static_cast<ReceiverMediaFatalReason>(snapshot.fatal_reason);
            next.generation = snapshot.session_generation;
            next.bottleneckSourceFrameId = snapshot.bottleneck_source_frame_id;
        }
    }
    const bool changed = !lastProjection_
        || lastProjection_->phase != next.phase
        || lastProjection_->bottleneck != next.bottleneck
        || lastProjection_->fatalReason != next.fatalReason
        || lastProjection_->generation != next.generation
        || lastProjection_->bottleneckSourceFrameId != next.bottleneckSourceFrameId;
    if (!force && !changed) return std::nullopt;
    next.revision = ++revision_;
    lastProjection_ = next;
    return Publication{next, callbacks_.projectionChanged};
}

std::uint64_t ReceiverProgressDriver::now_locked() const noexcept {
    const auto value = clock_ ? clock_() : 0;
    return value == 0 ? 1 : value;
}

void ReceiverProgressDriver::fail_closed_locked(std::uint64_t generation) noexcept {
    if (failedClosed_) return;
    failedClosed_ = true;
    if (generation != 0) generation_ = generation;
    if (core_) core_->close();
}

void ReceiverProgressDriver::publish(std::optional<Publication> publication) {
    if (publication && publication->callback) {
        publication->callback(publication->value);
    }
}

}  // namespace superconnect
