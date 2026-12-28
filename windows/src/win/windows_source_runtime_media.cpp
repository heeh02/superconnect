#include "win/windows_source_runtime.hpp"

#ifdef _WIN32

#include <algorithm>
#include <utility>

namespace superconnect {

void WindowsSourceRuntime::handle_session_ready() {
    if (stop_requested() || stopInFlight_ || !session_ || activeGeneration_ == 0 || !intent_) return;
    clear_media_backpressure();
    pacing_.reset(config_.videoConfig.refreshRate);
    const auto config = MfH264SourceEncoderConfig{
        static_cast<int>(intent_->monitor.width),
        static_cast<int>(intent_->monitor.height),
        intent_->monitor.rotation,
        static_cast<int>(config_.videoConfig.refreshRate),
        1,
        8'000'000,
        config_.preferHardwareEncoder,
        config_.callbacks.onEncoderPath,
    };
    if (!effects_.startEncoder) {
        begin_stop(StopMode::terminal);
        return;
    }
    const auto generation = activeGeneration_;
    if (!effects_.startEncoder(
            config, generation,
            [this](MfH264EncodedFrame frame) {
                Event event;
                event.type = EventType::encoderFrame;
                event.generation = frame.generation;
                event.encoded = std::move(frame);
                static_cast<void>(post(std::move(event)));
            },
            [this](std::uint64_t failedGeneration) {
                Event event;
                event.type = EventType::encoderTerminal;
                event.generation = failedGeneration;
                static_cast<void>(post(std::move(event)));
            })) {
        if (!stop_requested()) begin_stop(StopMode::terminal);
        return;
    }
    // Native startup can block. Record ownership before checking cancellation
    // so the worker drains every successful start exactly once.
    encoderStarted_ = true;
    if (stop_requested()) return;
    if (!effects_.startCapture) {
        begin_stop(StopMode::terminal);
        return;
    }
    if (!effects_.startCapture(
            intent_->monitor.monitor, generation,
            [this](WindowsSourceFrame frame) {
                Event event;
                event.type = EventType::captureFrame;
                event.generation = frame.generation;
                event.capture = std::move(frame);
                static_cast<void>(post(std::move(event)));
            },
            [this](std::uint64_t failedGeneration) {
                Event event;
                event.type = EventType::captureTerminal;
                event.generation = failedGeneration;
                static_cast<void>(post(std::move(event)));
            })) {
        if (!stop_requested()) begin_stop(StopMode::terminal);
        return;
    }
    captureStarted_ = true;
    if (stop_requested()) return;
    set_state(WindowsSourceRuntimeState::ready);
}

void WindowsSourceRuntime::handle_capture(WindowsSourceFrame frame) {
    if (frame.generation != activeGeneration_) return;
    if (!captureStarted_ || !encoderStarted_ || !session_ || !session_->records_active()) return;

    // Guard alternate capture adapters against geometry drift as well.
    if (!intent_ || frame.width != intent_->monitor.width || frame.height != intent_->monitor.height
        || frame.rotation != intent_->monitor.rotation) {
        log("Windows Source display geometry changed; select the monitor again");
        begin_stop(StopMode::terminal);
        return;
    }

    if (pendingRawFrame_
        && (frame.sourceFrameId <= pendingRawFrame_->sourceFrameId
            || frame.systemRelativeTime100ns <= pendingRawFrame_->systemRelativeTime100ns)) {
        begin_stop(StopMode::terminal);
        return;
    }
    pendingRawFrame_ = std::move(frame);
    submit_pending_raw_frame();
}

void WindowsSourceRuntime::submit_pending_raw_frame() {
    if (!pendingRawFrame_ || stopInFlight_ || encoderFrameInFlight_ || mediaWriteInFlight_) return;
    const auto now = WindowsSourcePacing::Clock::now();
    if (now < pacing_.next()) return;
    if (!session_ || !session_->records_active() || !session_->can_accept_video()) {
        clear_media_backpressure();
        begin_stop(StopMode::terminal);
        return;
    }
    if (!effects_.submitEncoderFrame) {
        clear_media_backpressure();
        begin_stop(StopMode::terminal);
        return;
    }
    if (stop_requested()) return;
    auto frame = std::move(*pendingRawFrame_);
    pendingRawFrame_.reset();
    pacing_.admitted(now);
    encoderFrameInFlight_ = true;
    if (!effects_.submitEncoderFrame(
            frame.texture.Get(), frame.sourceFrameId,
            frame.systemRelativeTime100ns, frame.rotation)) {
        clear_media_backpressure();
        begin_stop(StopMode::terminal);
    }
}

void WindowsSourceRuntime::handle_encoded(MfH264EncodedFrame frame) {
    if (frame.generation == 0 || frame.generation != activeGeneration_) return;
    if (!encoderFrameInFlight_) {
        clear_media_backpressure();
        begin_stop(StopMode::terminal);
        return;
    }
    encoderFrameInFlight_ = false;
    if (!session_ || !session_->records_active() || frame.annexB.empty()) {
        clear_media_backpressure();
        begin_stop(StopMode::terminal);
        return;
    }
    // With one raw frame in the encoder, a false readiness result is an invariant failure rather
    // than permission to drop a predictive access unit and corrupt the receiver chain.
    if (!session_->can_accept_video()) {
        clear_media_backpressure();
        begin_stop(StopMode::terminal);
        return;
    }
    if (stop_requested()) return;
    mediaWriteAdmission_ = true;
    const bool sent = session_->send_video(
        std::span(frame.annexB.data(), frame.annexB.size()),
        frame.sourceFrameId,
        static_cast<std::uint32_t>(
            std::max<std::int64_t>(0, frame.timestamp100ns / 10'000)),
        frame.keyframe);
    mediaWriteAdmission_ = false;
    if (stop_requested()) return;
    if (!sent) {
        clear_media_backpressure();
        begin_stop(StopMode::terminal);
        return;
    }
    pacing_.queued(frame.sourceFrameId);
    mediaWriteInFlight_ = true;
}

void WindowsSourceRuntime::handle_media_write_completed(bool success) {
    mediaWriteInFlight_ = false;
    if (!success) {
        clear_media_backpressure();
        if (!stopInFlight_) begin_stop(StopMode::terminal);
        return;
    }
    if (stopInFlight_ || activeGeneration_ == 0) {
        pendingRawFrame_.reset();
        return;
    }
    submit_pending_raw_frame();
}

void WindowsSourceRuntime::clear_media_backpressure() noexcept {
    pacing_.reset();
    pendingRawFrame_.reset();
    encoderFrameInFlight_ = false;
    mediaWriteInFlight_ = false;
    mediaWriteAdmission_ = false;
}

}  // namespace superconnect

#endif
