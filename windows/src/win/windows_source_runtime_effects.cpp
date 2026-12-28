#include "win/windows_source_runtime.hpp"

#ifdef _WIN32

#include "win/windows_source_view.hpp"

#include <stdexcept>
#include <utility>

namespace superconnect {
namespace {

class CanonicalSourceSessionPort final : public WindowsSourceSessionPort {
public:
    CanonicalSourceSessionPort(
        std::string localPeerId,
        std::string deviceName,
        SourceVideoConfig videoConfig,
        std::shared_ptr<SourceAuthenticator> authenticator,
        SourceSessionCallbacks callbacks,
        std::uint64_t generation
    ) : session_(
            std::move(localPeerId), std::move(deviceName), videoConfig,
            std::move(authenticator), std::move(callbacks), generation) {}

    void start() override { session_.start(); }
    void stop() override { session_.stop(); }
    void transport_opened(std::uint64_t operation) override {
        session_.transport_opened(operation);
    }
    void transport_closed() override { session_.transport_closed(); }
    void transport_failed() override { session_.transport_failed(); }
    void handshake_timer_fired(std::uint64_t token) override {
        session_.handshake_timer_fired(token);
    }
    void ingest(std::span<const std::uint8_t> bytes) override { session_.ingest(bytes); }
    bool records_active() const noexcept override { return session_.records_active(); }
    bool can_accept_video() const noexcept override { return session_.can_accept_video(); }
    bool send_video(
        std::span<const std::uint8_t> annexB,
        std::uint64_t sourceFrameId,
        std::uint32_t captureTimeMs,
        bool keyframe
    ) override {
        return session_.send_video(annexB, sourceFrameId, captureTimeMs, keyframe);
    }

private:
    SourceSession session_;
};

}  // namespace

void WindowsSourceRuntime::install_default_effects() {
    if (!effects_.startTransport || !effects_.writeTransport || !effects_.stopTransport) {
        transport_ = std::make_unique<WindowsSourceTransport>();
        effects_.startTransport = [this](
            const WindowsSourceEndpoint& endpoint,
            WindowsSourceTransportIdentity identity,
            WindowsSourceTransportCallbacks callbacks
        ) {
            return transport_->start(endpoint, identity, std::move(callbacks));
        };
        effects_.writeTransport = [this](
            WindowsSourceTransportIdentity identity,
            std::uint64_t operation,
            std::vector<std::uint8_t> bytes
        ) { return transport_->enqueue(identity, operation, std::move(bytes)); };
        effects_.stopTransport = [this] { transport_->stop_and_drain(); };
    }
    if (!effects_.startEncoder || !effects_.submitEncoderFrame
        || !effects_.requestKeyframe || !effects_.stopEncoder) {
        encoder_ = std::make_unique<MfH264SourceEncoder>();
        effects_.startEncoder = [this](
            const MfH264SourceEncoderConfig& config,
            std::uint64_t generation,
            MfH264SourceEncoder::OutputCallback callback,
            MfH264SourceEncoder::TerminalCallback terminal
        ) { return encoder_->start(config, generation, std::move(callback), std::move(terminal)); };
        effects_.submitEncoderFrame = [this](
            ID3D11Texture2D* texture,
            std::uint64_t frameId,
            std::int64_t compositorTime,
            DXGI_MODE_ROTATION rotation
        ) { return encoder_->submit_frame(texture, frameId, compositorTime, rotation); };
        effects_.requestKeyframe = [this] { return encoder_->request_keyframe(); };
        effects_.stopEncoder = [this] { encoder_->stop_and_drain(); };
    }
    if (!effects_.startCapture || !effects_.stopCapture) {
        capture_ = std::make_unique<WindowsSourceCapture>();
        effects_.startCapture = [this](
            HMONITOR monitor,
            std::uint64_t generation,
            WindowsSourceCapture::FrameCallback callback,
            WindowsSourceCapture::TerminalCallback terminal
        ) {
            if (!intent_ || monitor != intent_->monitor.monitor
                || !WindowsSourceView::monitor_available(intent_->monitor)
                || stop_requested()) return false;
            return capture_->start(
                monitor, generation, std::move(callback), std::move(terminal), config_.videoConfig.refreshRate);
        };
        effects_.stopCapture = [this] { capture_->stop_and_drain(); };
    }
    if (!effects_.makeSession) {
        effects_.makeSession = [](
            std::string localPeerId,
            std::string deviceName,
            SourceVideoConfig videoConfig,
            std::shared_ptr<SourceAuthenticator> authenticator,
            SourceSessionCallbacks callbacks,
            std::uint64_t generation
        ) -> std::unique_ptr<WindowsSourceSessionPort> {
            return std::make_unique<CanonicalSourceSessionPort>(
                std::move(localPeerId), std::move(deviceName), videoConfig,
                std::move(authenticator), std::move(callbacks), generation);
        };
    }
}

SourceSessionCallbacks WindowsSourceRuntime::make_source_callbacks() {
    SourceSessionCallbacks callbacks;
    const auto sessionGeneration = activeGeneration_;
    callbacks.openTransport = [this](std::uint64_t operation) {
        if (operation == 0 || !intent_ || activeGeneration_ == 0 || activeAttempt_ == 0
            || !effects_.startTransport || stop_requested()) return false;
        const WindowsSourceTransportIdentity identity{
            activeGeneration_, activeAttempt_, operation};
        activeTransport_ = identity;
        const bool started = effects_.startTransport(
            intent_->endpoint, identity, make_transport_callbacks());
        transportStarted_ = started;
        if (!started) activeTransport_.reset();
        publish_snapshot();
        return started;
    };
    callbacks.write = [this](
        std::vector<std::uint8_t> bytes,
        SourceSessionCallbacks::WriteCompletion completion
    ) {
        if (!activeTransport_ || bytes.empty() || nextWriteOperation_ == 0
            || !effects_.writeTransport || (mediaWriteAdmission_ && stop_requested())) return false;
        const auto operation = nextWriteOperation_++;
        if (nextWriteOperation_ == 0) return false;
        const auto kind = mediaWriteAdmission_ ? PendingWriteKind::media
                                               : PendingWriteKind::control;
        pendingWrites_.emplace(
            operation, PendingWrite{*activeTransport_, std::move(completion), kind});
        if (!effects_.writeTransport(*activeTransport_, operation, std::move(bytes))) {
            pendingWrites_.erase(operation);
            return false;
        }
        return true;
    };
    callbacks.armHandshakeTimer = [this, sessionGeneration](std::uint64_t token) {
        if (token == 0 || handshakeTimer_ || sessionGeneration == 0
            || sessionGeneration != activeGeneration_ || stopInFlight_) return false;
        handshakeTimer_.emplace(token, std::chrono::steady_clock::now());
        return true;
    };
    callbacks.cancelHandshakeTimer = [this, sessionGeneration](std::uint64_t token) {
        if (sessionGeneration == activeGeneration_ && handshakeTimer_
            && handshakeTimer_->token == token) handshakeTimer_.reset();
    };
    callbacks.advanceHandshakeTimer = [this, sessionGeneration](
        std::uint64_t token, SourceHandshakeStage stage
    ) {
        return sessionGeneration == activeGeneration_ && !stopInFlight_ && handshakeTimer_
            && handshakeTimer_->advance(token, stage, std::chrono::steady_clock::now());
    };
    callbacks.onState = [this, sessionGeneration](SourceSessionState state) {
        Event event;
        event.type = EventType::sessionState;
        event.generation = sessionGeneration;
        event.sessionState = state;
        static_cast<void>(post(std::move(event)));
    };
    callbacks.onReady = [this, sessionGeneration] {
        Event event;
        event.type = EventType::sessionReady;
        event.generation = sessionGeneration;
        static_cast<void>(post(std::move(event)));
    };
    callbacks.onStreaming = [this, sessionGeneration] {
        Event event;
        event.type = EventType::sessionStreaming;
        event.generation = sessionGeneration;
        static_cast<void>(post(std::move(event)));
    };
    callbacks.onCloseTransport = [this, sessionGeneration] {
        Event event;
        event.type = EventType::sessionCloseTransport;
        event.generation = sessionGeneration;
        static_cast<void>(post(std::move(event)));
    };
    callbacks.onRequestKeyframe = [this, sessionGeneration](std::uint32_t reason) {
        Event event;
        event.type = EventType::sessionKeyframe;
        event.generation = sessionGeneration;
        event.reason = reason;
        static_cast<void>(post(std::move(event)));
    };
    // SourceSession invokes this synchronously from the worker-owned ingress path.
    callbacks.onReceiverProgress = [this, sessionGeneration](const ScReceiverProgressWireV1& wire) {
        if (sessionGeneration == activeGeneration_ && encoderStarted_ && !stopInFlight_) {
            const auto feedback = pacing_.observe(wire);
            if (config_.callbacks.onPacingFeedback) {
                try { config_.callbacks.onPacingFeedback(feedback); }
                catch (...) { /* Diagnostic observers must not interrupt media. */ }
            }
        }
    };
    callbacks.onLog = [this](std::string message) { log(std::move(message)); };
    callbacks.onCapabilityBinding = [](const SourceCapabilityBinding& binding) {
        return binding.negotiated
            && binding.localRole == SC_COLLABORATION_INTENT_ROLE_SOURCE
            && binding.peerRole == SC_COLLABORATION_INTENT_ROLE_SINK
            && binding.projection == SC_COLLABORATION_INTENT_SOURCE_MIRROR
            && binding.inputPolicy == SC_COLLABORATION_INTENT_INPUT_VIEW_ONLY
            && binding.transportPreference == SC_COLLABORATION_INTENT_TRANSPORT_RELIABLE
            && binding.topology == SC_COLLABORATION_INTENT_TOPOLOGY_DIRECT;
    };
    return callbacks;
}

WindowsSourceTransportCallbacks WindowsSourceRuntime::make_transport_callbacks() {
    return {
        .onConnected = [this](WindowsSourceTransportIdentity identity) {
            Event event;
            event.type = EventType::transportConnected;
            event.transport = identity;
            static_cast<void>(post(std::move(event)));
        },
        .onBytes = [this](
            WindowsSourceTransportIdentity identity,
            std::vector<std::uint8_t> bytes
        ) {
            Event event;
            event.type = EventType::transportBytes;
            event.transport = identity;
            event.bytes = std::move(bytes);
            static_cast<void>(post(std::move(event)));
        },
        .onWriteCompleted = [this](
            WindowsSourceTransportIdentity identity,
            std::uint64_t operation,
            bool success
        ) {
            Event event;
            event.type = EventType::transportWriteCompleted;
            event.transport = identity;
            event.operation = operation;
            event.success = success;
            static_cast<void>(post(std::move(event)));
        },
        .onClosed = [this](WindowsSourceTransportIdentity identity) {
            Event event;
            event.type = EventType::transportClosed;
            event.transport = identity;
            static_cast<void>(post(std::move(event)));
        },
    };
}

void WindowsSourceRuntime::publish_snapshot() {
    ScSourceLifecycleSnapshotV1 lifecycleSnapshot{};
    lifecycleSnapshot.struct_size = sizeof(lifecycleSnapshot);
    lifecycleSnapshot.api_version = SC_API_VERSION_V1;
    ScConnectionRecoverySnapshotV1 recoverySnapshot{};
    recoverySnapshot.struct_size = sizeof(recoverySnapshot);
    recoverySnapshot.api_version = SC_API_VERSION_V1;
    const auto lifecycleStatus = lifecycle_.snapshot(lifecycleSnapshot);
    const auto recoveryStatus = recovery_
        ? recovery_->snapshot(recoverySnapshot) : SC_INVALID_ARGUMENT;
    std::scoped_lock lock(snapshotMutex_);
    snapshot_.generation = activeGeneration_;
    snapshot_.streamEpoch = nextStreamEpoch_ == 0 ? 0 : nextStreamEpoch_ - 1;
    snapshot_.transportRunning = transportStarted_;
    snapshot_.encoderRunning = encoderStarted_;
    snapshot_.captureRunning = captureStarted_;
    snapshot_.lifecyclePhase = lifecycleStatus == SC_OK ? lifecycleSnapshot.phase : 0;
    snapshot_.recoveryPhase = recoveryStatus == SC_OK ? recoverySnapshot.phase : 0;
}

void WindowsSourceRuntime::arm_recovery_timer(const RustConnectionRecoveryEffect& effect) {
    if (effect.timer == 0 || effect.delayMs == 0) return;
    // A retry may coexist with the overall recovery window.
    auto& slot = effect.value == SC_CONNECTION_TIMER_RETRY ? retryTimer_ : recoveryTimer_;
    slot = RuntimeTimer{
        RuntimeTimer::Kind::recovery, effect.timer,
        std::chrono::steady_clock::now() + std::chrono::milliseconds(effect.delayMs),
    };
}

void WindowsSourceRuntime::cancel_timer(std::uint64_t token) {
    if (recoveryTimer_ && recoveryTimer_->token == token) recoveryTimer_.reset();
    if (retryTimer_ && retryTimer_->token == token) retryTimer_.reset();
}

void WindowsSourceRuntime::complete_pending_writes(bool success) {
    auto pending = std::move(pendingWrites_);
    pendingWrites_.clear();
    for (auto& [operation, write] : pending) {
        static_cast<void>(operation);
        if (write.completion) write.completion(success);
    }
}

}  // namespace superconnect

#endif
