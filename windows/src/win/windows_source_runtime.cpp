#include "win/windows_source_runtime.hpp"

#ifdef _WIN32

#include <objbase.h>

#include <utility>

namespace superconnect {

WindowsSourceRuntime::WindowsSourceRuntime(WindowsSourceRuntimeConfig config)
    : config_(std::move(config)),
      effects_(config_.effects),
      lifecycle_(config_.firstLifecycleGeneration),
      recovery_(std::make_unique<RustConnectionRecovery>(config_.firstRecoveryRequestId, config_.recoveryWindowMs)),
      nextStreamEpoch_(config_.videoConfig.streamEpoch == 0
                           ? 1
                           : config_.videoConfig.streamEpoch) {
    install_default_effects();
    publish_snapshot();
    worker_ = std::jthread([this](std::stop_token token) { worker_loop(token); });
}

WindowsSourceRuntime::~WindowsSourceRuntime() {
    shutdown();
    if (worker_.joinable()) {
        worker_.request_stop();
        queueReady_.notify_all();
        worker_.join();
    }
}

bool WindowsSourceRuntime::share(
    const WindowsSourceShareIntent& intent,
    bool receiverStopped
) {
    if (!receiverStopped || !valid_intent(intent)) return false;
    Event event;
    event.type = EventType::share;
    event.intent = intent;
    event.receiverStopped = true;
    return post(std::move(event));
}

bool WindowsSourceRuntime::stop() {
    return request_stop(StopIntent::user);
}

void WindowsSourceRuntime::shutdown() noexcept {
    static_cast<void>(request_stop(StopIntent::shutdown));
}

bool WindowsSourceRuntime::request_stop(StopIntent intent) noexcept {
    {
        // Stop has its own slot. It cannot overflow or wait behind a media
        // timer, and its admission is serialized with Share and frame posts.
        std::scoped_lock lock(queueMutex_);
        if (stopIntent_.load() == StopIntent::shutdown) return false;
        if (intent == StopIntent::user && !stop_requested()) {
            std::scoped_lock snapshotLock(snapshotMutex_);
            if (snapshot_.state == WindowsSourceRuntimeState::idle && !snapshot_.sourceStartQueued) {
                return true;
            }
        }
        stopIntent_.store(intent);
    }
    queueReady_.notify_one();
    return true;
}

WindowsSourceRuntimeSnapshot WindowsSourceRuntime::snapshot() const noexcept {
    std::scoped_lock lock(snapshotMutex_);
    return snapshot_;
}

bool WindowsSourceRuntime::post(Event event) {
    {
        std::scoped_lock lock(queueMutex_);
        if (stop_requested()) return false;
        if (event.type == EventType::share) {
            std::scoped_lock snapshotLock(snapshotMutex_);
            if (queue_.size() >= kMaximumQueuedEvents || snapshot_.sourceStartQueued
                || snapshot_.state != WindowsSourceRuntimeState::idle) {
                return false;
            }
            snapshot_.sourceStartQueued = true;
        }
        if (event.type == EventType::captureFrame) {
            for (auto& queued : queue_) {
                if (queued.type == EventType::captureFrame && queued.generation == event.generation) {
                    queued.capture = std::move(event.capture);
                    queueReady_.notify_one();
                    return true;
                }
            }
            if (queue_.size() >= kMaximumQueuedEvents) {
                // Capture is the only replaceable event. Transport/control overflow is fatal.
                return true;
            }
        }
        if (queue_.size() >= kMaximumQueuedEvents) {
            overflowTerminal_.store(true);
            queueReady_.notify_one();
            return false;
        }
        queue_.push_back(std::move(event));
    }
    queueReady_.notify_one();
    return true;
}

void WindowsSourceRuntime::worker_loop(std::stop_token token) {
    const HRESULT comStatus = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    if (FAILED(comStatus)) {
        log("Windows Source runtime worker could not initialize MTA COM");
        {
            std::scoped_lock lock(snapshotMutex_);
            snapshot_.sourceStartQueued = false;
        }
        publish_snapshot();
        set_state(WindowsSourceRuntimeState::terminal);
        return;
    }
    struct ComApartment final {
        ~ComApartment() { CoUninitialize(); }
    } comApartment;

    for (;;) {
        Event event;
        bool haveEvent = false;
        std::optional<std::deque<Event>> retired;
        {
            std::unique_lock lock(queueMutex_);
            for (;;) {
                const auto stop = stopIntent_.load();
                if (stop != StopIntent::none) {
                    event.type = stop == StopIntent::shutdown ? EventType::shutdown : EventType::stop;
                    retired.emplace().swap(queue_);
                    overflowTerminal_.store(false);
                    haveEvent = true;
                    break;
                }
                if (overflowTerminal_.exchange(false)) {
                    event.type = EventType::queueOverflow;
                    haveEvent = true;
                    break;
                }
                std::optional<RuntimeTimer> timer = recoveryTimer_;
                if (retryTimer_ && (!timer || retryTimer_->deadline < timer->deadline)) timer = retryTimer_;
                if (handshakeTimer_ && (!timer || handshakeTimer_->deadline < timer->deadline)) {
                    timer = RuntimeTimer{RuntimeTimer::Kind::handshake,
                                         handshakeTimer_->token, handshakeTimer_->deadline};
                }
                if (pendingRawFrame_ && !encoderFrameInFlight_ && !mediaWriteInFlight_
                    && (!timer || pacing_.next() < timer->deadline)) {
                    timer = RuntimeTimer{RuntimeTimer::Kind::media, activeGeneration_, pacing_.next()};
                }
                // Queued bytes must not starve a deadline. A pending stop wins.
                const auto now = std::chrono::steady_clock::now();
                // Coalesce the newer raw frame if it was already queued when
                // the pacer woke. Never postpone a connection deadline for it.
                if (!queue_.empty() && (!timer || now < timer->deadline
                    || (timer->kind == RuntimeTimer::Kind::media
                        && queue_.front().type == EventType::captureFrame
                        && queue_.front().generation == activeGeneration_))) {
                    event = std::move(queue_.front());
                    queue_.pop_front();
                    haveEvent = true;
                    break;
                }
                if (timer) {
                    if (now >= timer->deadline) {
                        event.type = EventType::timer;
                        event.token = timer->token;
                        event.reason = static_cast<std::uint32_t>(timer->kind);
                        haveEvent = true;
                        break;
                    }
                    queueReady_.wait_until(lock, token, timer->deadline, [this] {
                        return stop_requested() || !queue_.empty() || overflowTerminal_.load();
                    });
                } else {
                    queueReady_.wait(lock, token, [this] {
                        return stop_requested() || !queue_.empty() || overflowTerminal_.load();
                    });
                }
                if (token.stop_requested() && !stop_requested()
                    && queue_.empty() && !overflowTerminal_.load()) break;
            }
        }
        // Release any queued texture references on the owner outside queueMutex_.
        retired.reset();
        if (!haveEvent) break;
        if (event.type == EventType::shutdown) {
            // A user drain can already have reached Idle. Still retire any
            // Share accepted from its idle callback before Shutdown arrived.
            const auto current = snapshot();
            if (current.state != WindowsSourceRuntimeState::idle || current.sourceStartQueued) {
                begin_stop(StopMode::user);
            }
            break;
        }
        if (event.type == EventType::stop || !stop_requested()) dispatch(std::move(event));
    }
    if (!stopInFlight_ && (activeGeneration_ != 0 || session_ || transportStarted_)) {
        begin_stop(StopMode::user);
    }
}

void WindowsSourceRuntime::dispatch(Event event) {
    switch (event.type) {
    case EventType::share:
        handle_share(event.intent, event.receiverStopped);
        break;
    case EventType::stop: {
        if (recovery_) {
            RustConnectionRecoveryEffects effects;
            if (recovery_->user_disconnected(effects) == SC_OK) apply_recovery(effects);
        }
        begin_stop(StopMode::user);
        break;
    }
    case EventType::transportConnected:
        handle_transport_connected(event.transport);
        break;
    case EventType::transportBytes:
        handle_transport_bytes(event.transport, std::move(event.bytes));
        break;
    case EventType::transportWriteCompleted:
        handle_transport_write(event.transport, event.operation, event.success);
        break;
    case EventType::transportClosed:
        handle_transport_closed(event.transport);
        break;
    case EventType::queueOverflow:
        if (!stopInFlight_) begin_stop(StopMode::terminal);
        break;
    case EventType::sessionReady:
        if (event.generation != 0 && event.generation == activeGeneration_) {
            handle_session_ready();
        }
        break;
    case EventType::sessionStreaming:
        if (event.generation != 0 && event.generation == activeGeneration_
            && !stopInFlight_) {
            set_state(WindowsSourceRuntimeState::streaming);
        }
        break;
    case EventType::sessionState:
        if (event.generation == 0 || event.generation != activeGeneration_) break;
        if (event.sessionState == SourceSessionState::authenticating) {
            if (!stopInFlight_) set_state(WindowsSourceRuntimeState::authenticating);
        } else if (event.sessionState == SourceSessionState::failed
                   && !stopInFlight_ && activeGeneration_ != 0) {
            begin_stop(StopMode::terminal);
        } else if (event.sessionState == SourceSessionState::closed && !stopInFlight_) {
            if (activeGeneration_ != 0) begin_stop(StopMode::recover);
        }
        break;
    case EventType::sessionCloseTransport:
        if (event.generation != 0 && event.generation == activeGeneration_
            && !stopInFlight_ && activeGeneration_ != 0) {
            begin_stop(StopMode::terminal);
        }
        break;
    case EventType::sessionKeyframe:
        if (event.generation == 0 || event.generation != activeGeneration_) break;
        if (stopInFlight_) break;
        // A peer can receive VIDEO_CONFIG and request a keyframe before the
        // writer reports completion. Encoder startup already forces an IDR.
        if (!encoderStarted_ && session_ && session_->records_active()) break;
        if (!encoderStarted_ || !effects_.requestKeyframe || !effects_.requestKeyframe()) {
            begin_stop(StopMode::terminal);
        }
        break;
    case EventType::captureFrame:
        handle_capture(std::move(event.capture));
        break;
    case EventType::captureTerminal:
    case EventType::encoderTerminal:
        if (event.generation != 0 && event.generation == activeGeneration_
            && !stopInFlight_) begin_stop(StopMode::terminal);
        break;
    case EventType::encoderFrame:
        handle_encoded(std::move(event.encoded));
        break;
    case EventType::timer:
        if (event.reason == static_cast<std::uint32_t>(RuntimeTimer::Kind::media)) {
            if (event.token == activeGeneration_) submit_pending_raw_frame();
        } else {
            handle_timer(event.token, static_cast<RuntimeTimer::Kind>(event.reason));
        }
        break;
    case EventType::shutdown:
        break;
    }
}

}  // namespace superconnect

#endif
