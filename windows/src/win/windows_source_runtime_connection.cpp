#include "win/windows_source_runtime.hpp"

#ifdef _WIN32

#include <stdexcept>
#include <utility>

namespace superconnect {
namespace {

bool valid_rotation(DXGI_MODE_ROTATION rotation) noexcept {
    return rotation == DXGI_MODE_ROTATION_IDENTITY
        || rotation == DXGI_MODE_ROTATION_ROTATE90
        || rotation == DXGI_MODE_ROTATION_ROTATE180
        || rotation == DXGI_MODE_ROTATION_ROTATE270;
}

}  // namespace

void WindowsSourceRuntime::handle_share(
    const WindowsSourceShareIntent& intent,
    bool receiverStopped
) {
    {
        std::scoped_lock lock(snapshotMutex_);
        // Publish the transition atomically. The UI must never restart the
        // listener between dequeuing a Share and starting its first dial.
        snapshot_.sourceStartQueued = false;
        if (!receiverStopped || stopInFlight_ || session_ || activeAttempt_ != 0
            || snapshot_.state != WindowsSourceRuntimeState::idle) return;
        snapshot_.state = WindowsSourceRuntimeState::selecting;
    }
    intent_ = intent;
    endpointId_ = endpoint_id(intent.endpoint);
    if (!recovery_ || !recovery_->available() || endpointId_ == 0) {
        log("Windows Source recovery owner unavailable");
        set_state(WindowsSourceRuntimeState::terminal);
        return;
    }
    RustConnectionRecoveryEffects effects;
    if (recovery_->start(effects) != SC_OK) {
        log("Windows Source recovery start failed");
        set_state(WindowsSourceRuntimeState::terminal);
        return;
    }
    apply_recovery(effects);
    if (nextPathGeneration_ == 0) {
        log("Windows Source path generation exhausted");
        set_state(WindowsSourceRuntimeState::terminal);
        return;
    }
    RustConnectionRecoveryEffects pathEffects;
    if (recovery_->path_changed(nextPathGeneration_++, true, true, pathEffects) != SC_OK) {
        log("Windows Source path observation failed");
        set_state(WindowsSourceRuntimeState::terminal);
        return;
    }
    apply_recovery(pathEffects);
}

void WindowsSourceRuntime::handle_transport_connected(
    const WindowsSourceTransportIdentity& identity
) {
    if (!active_transport(identity) || !session_) return;
    session_->transport_opened(identity.operation);
    if (!recovery_ || activeAttempt_ == 0) return;
    RustConnectionRecoveryEffects effects;
    if (recovery_->dial_succeeded(activeAttempt_, effects) != SC_OK) {
        begin_stop(StopMode::terminal);
        return;
    }
    apply_recovery(effects);
}

void WindowsSourceRuntime::handle_transport_bytes(
    const WindowsSourceTransportIdentity& identity,
    std::vector<std::uint8_t> bytes
) {
    if (!active_transport(identity) || !session_ || bytes.empty()) return;
    session_->ingest(std::span(bytes.data(), bytes.size()));
}

void WindowsSourceRuntime::handle_transport_write(
    const WindowsSourceTransportIdentity& identity,
    std::uint64_t operation,
    bool success
) {
    if (!active_transport(identity) || operation == 0) return;
    const auto found = pendingWrites_.find(operation);
    if (found == pendingWrites_.end()) return;
    const auto kind = found->second.kind;
    auto completion = std::move(found->second.completion);
    pendingWrites_.erase(found);
    if (completion) completion(success);
    if (kind == PendingWriteKind::media) handle_media_write_completed(success);
}

void WindowsSourceRuntime::handle_transport_closed(
    const WindowsSourceTransportIdentity& identity
) {
    if (!active_transport(identity) || stopInFlight_) return;
    if (session_) {
        if (recoverySession_ == 0) session_->transport_failed();
        else session_->transport_closed();
    }
    RustConnectionRecoveryEffects effects;
    if (!recovery_) {
        begin_stop(StopMode::terminal);
        return;
    }
    const auto failure = SC_CONNECTION_FAILURE_NETWORK_UNREACHABLE;
    const auto status = recoverySession_ != 0
        ? recovery_->connection_lost(recoverySession_, failure, effects)
        : recovery_->dial_failed(activeAttempt_, failure, effects);
    if (status != SC_OK) {
        begin_stop(StopMode::terminal);
        return;
    }
    // Drain the old transport before applying a fallback dial. A fixed manual
    // address is not a fresh discovery until the next retry timer fires.
    const bool lostSession = recoverySession_ != 0;
    begin_stop(StopMode::recover);
    apply_recovery(effects, lostSession);
}

void WindowsSourceRuntime::handle_timer(
    std::uint64_t token,
    RuntimeTimer::Kind kind
) {
    if (token == 0) return;
    if (kind == RuntimeTimer::Kind::handshake) {
        if (!handshakeTimer_ || handshakeTimer_->token != token) return;
        handshakeTimer_.reset();
        if (session_) session_->handshake_timer_fired(token);
        return;
    }
    if (!recovery_ || ((!recoveryTimer_ || recoveryTimer_->token != token)
        && (!retryTimer_ || retryTimer_->token != token))) return;
    cancel_timer(token);
    RustConnectionRecoveryEffects effects;
    if (recovery_->timer_fired(token, effects) == SC_OK) apply_recovery(effects);
}

void WindowsSourceRuntime::begin_attempt(const RustConnectionRecoveryEffect& effect) {
    if (stopInFlight_) {
        pendingDial_ = effect;
        return;
    }
    if (effect.attempt == 0 || !intent_ || session_ || activeAttempt_ != 0) return;
    clear_media_backpressure();
    activeAttempt_ = effect.attempt;
    if (recovery_) {
        RustConnectionRecoveryEffects ignored;
        if (recovery_->dial_started(activeAttempt_, ignored) != SC_OK) {
            begin_stop(StopMode::terminal);
            return;
        }
    }
    RustSourceLifecycleEffect lifecycleEffect;
    if (lifecycle_.start(lifecycleEffect) != SC_OK
        || lifecycleEffect.type != SC_SOURCE_LIFECYCLE_EFFECT_START_DRIVERS
        || lifecycleEffect.generation == 0) {
        log("Windows Source lifecycle start was rejected");
        begin_stop(StopMode::terminal);
        return;
    }
    activeGeneration_ = lifecycleEffect.generation;
    if (nextStreamEpoch_ == 0) {
        begin_stop(StopMode::terminal);
        return;
    }
    SourceVideoConfig video = config_.videoConfig;
    video.width = intent_->monitor.width;
    video.height = intent_->monitor.height;
    video.streamEpoch = nextStreamEpoch_++;
    if (nextStreamEpoch_ == 0) {
        begin_stop(StopMode::terminal);
        return;
    }
    activeTransport_ = {};
    try {
        session_ = effects_.makeSession(
            config_.localPeerId, config_.deviceName, video,
            config_.authenticator, make_source_callbacks(), activeGeneration_);
    } catch (const std::exception&) {
        session_.reset();
    }
    if (!session_) {
        log("Windows Source canonical session construction failed");
        begin_stop(StopMode::terminal);
        return;
    }
    set_state(WindowsSourceRuntimeState::connecting);
    session_->start();
}

void WindowsSourceRuntime::begin_stop(StopMode mode) {
    if (stopInFlight_) {
        if (mode == StopMode::terminal) stopMode_ = StopMode::terminal;
        return;
    }
    clear_media_backpressure();
    stopMode_ = mode;
    if (activeGeneration_ == 0 && !session_ && !transportStarted_
        && !encoderStarted_ && !captureStarted_) {
        finish_stop();
        return;
    }
    stopInFlight_ = true;
    set_state(WindowsSourceRuntimeState::stopping);
    if (session_) session_->stop();
    if (captureStarted_ && effects_.stopCapture) effects_.stopCapture();
    captureStarted_ = false;
    if (encoderStarted_ && effects_.stopEncoder) effects_.stopEncoder();
    encoderStarted_ = false;
    if (transportStarted_ && effects_.stopTransport) effects_.stopTransport();
    transportStarted_ = false;
    complete_pending_writes(false);
    if (session_) {
        session_->transport_closed();
        session_.reset();
    }
    const auto generation = activeGeneration_;
    if (generation != 0) {
        RustSourceLifecycleEffect stopEffect;
        if (lifecycle_.stop(stopEffect) == SC_OK
            && stopEffect.type == SC_SOURCE_LIFECYCLE_EFFECT_STOP_DRIVERS) {
            RustSourceLifecycleEffect drained;
            if (lifecycle_.stop_drained(generation, drained) != SC_OK
                || drained.type != SC_SOURCE_LIFECYCLE_EFFECT_STOPPED) {
                log("Windows Source lifecycle STOPPED was not accepted after native drain");
            }
        } else {
            log("Windows Source lifecycle stop was rejected");
        }
    }
    activeGeneration_ = 0;
    activeAttempt_ = 0;
    recoverySession_ = 0;
    activeTransport_.reset();
    handshakeTimer_.reset();
    finish_stop();
}

void WindowsSourceRuntime::finish_stop() {
    stopInFlight_ = false;
    {
        std::scoped_lock lock(snapshotMutex_);
        snapshot_.sourceStartQueued = false;
    }
    if (stopMode_ != StopMode::recover) {
        recoveryTimer_.reset();
        retryTimer_.reset();
    }
    if (stopMode_ == StopMode::user) {
        recovery_ = std::make_unique<RustConnectionRecovery>(
            config_.firstRecoveryRequestId, config_.recoveryWindowMs);
        pendingDial_.reset();
        intent_.reset();
        endpointId_ = 0;
        set_state(WindowsSourceRuntimeState::idle);
        if (config_.callbacks.onIdle) config_.callbacks.onIdle();
    } else if (stopMode_ == StopMode::recover) {
        set_state(WindowsSourceRuntimeState::recovering);
        if (pendingDial_) {
            const auto dial = *pendingDial_;
            pendingDial_.reset();
            begin_attempt(dial);
        }
    } else {
        set_state(WindowsSourceRuntimeState::terminal);
    }
    publish_snapshot();
}

void WindowsSourceRuntime::apply_recovery(
    RustConnectionRecoveryEffects& effects, bool allowSameEndpoint
) {
    bool refreshed = false;
    for (std::size_t index = 0; index < effects.count; ++index) {
        const auto& effect = effects.values[index];
        switch (effect.type) {
        case SC_CONNECTION_EFFECT_REFRESH_DISCOVERY:
            refreshed = allowSameEndpoint;
            break;
        case SC_CONNECTION_EFFECT_WAIT_FOR_PATH:
            if (!stopInFlight_) set_state(WindowsSourceRuntimeState::recovering);
            break;
        case SC_CONNECTION_EFFECT_DIAL:
            begin_attempt(effect);
            break;
        case SC_CONNECTION_EFFECT_CANCEL_ATTEMPT:
            if (effect.attempt == activeAttempt_ && !session_) begin_stop(StopMode::recover);
            break;
        case SC_CONNECTION_EFFECT_ARM_TIMER:
            arm_recovery_timer(effect);
            break;
        case SC_CONNECTION_EFFECT_CANCEL_TIMER:
            cancel_timer(effect.timer);
            break;
        case SC_CONNECTION_EFFECT_CLOSE_SESSION:
            if (effect.session != 0 && effect.session == recoverySession_) begin_stop(StopMode::recover);
            break;
        case SC_CONNECTION_EFFECT_NOTIFY_RECOVERING:
            if (!stopInFlight_) set_state(WindowsSourceRuntimeState::recovering);
            break;
        case SC_CONNECTION_EFFECT_NOTIFY_CONNECTED:
            recoverySession_ = effect.session;
            if (!stopInFlight_) set_state(WindowsSourceRuntimeState::connecting);
            break;
        case SC_CONNECTION_EFFECT_NOTIFY_TERMINAL:
            begin_stop(StopMode::terminal);
            break;
        default:
            begin_stop(StopMode::terminal);
            break;
        }
    }
    if (refreshed && !stopInFlight_ && intent_ && activeAttempt_ == 0 && !session_
        && recovery_) {
        ScConnectionRecoverySnapshotV1 snapshot{};
        snapshot.struct_size = sizeof(snapshot);
        snapshot.api_version = SC_API_VERSION_V1;
        if (recovery_->snapshot(snapshot) == SC_OK && snapshot.discovery_generation != 0) {
            RustConnectionRecoveryEffects next;
            if (recovery_->endpoint_observed(
                    snapshot.discovery_generation, endpointId_, next) == SC_OK) {
                apply_recovery(next);
            }
        }
    }
    publish_snapshot();
}

void WindowsSourceRuntime::set_state(WindowsSourceRuntimeState state) {
    {
        std::scoped_lock lock(snapshotMutex_);
        snapshot_.state = state;
    }
    publish_snapshot();
    if (config_.callbacks.onState) config_.callbacks.onState(state);
}

void WindowsSourceRuntime::log(std::string message) {
    if (config_.callbacks.onLog) config_.callbacks.onLog(std::move(message));
}

bool WindowsSourceRuntime::active_transport(
    const WindowsSourceTransportIdentity& identity
) const noexcept {
    return activeTransport_.has_value() && *activeTransport_ == identity
        && identity.generation == activeGeneration_
        && identity.attempt == activeAttempt_;
}

bool WindowsSourceRuntime::valid_intent(
    const WindowsSourceShareIntent& intent
) const noexcept {
    return intent.endpoint.valid()
        && intent.monitor.monitor != nullptr
        && intent.monitor.width >= 2 && intent.monitor.height >= 2
        && (intent.monitor.width % 2) == 0 && (intent.monitor.height % 2) == 0
        && valid_rotation(intent.monitor.rotation);
}

std::uint64_t WindowsSourceRuntime::endpoint_id(
    const WindowsSourceEndpoint& endpoint
) const noexcept {
    std::uint64_t hash = 14'695'981'039'346'656'037ULL;
    for (const auto value : endpoint.host) {
        hash ^= static_cast<std::uint8_t>(value);
        hash *= 1'099'511'628'211ULL;
    }
    hash ^= endpoint.port;
    hash *= 1'099'511'628'211ULL;
    return hash == 0 ? 1 : hash;
}

}  // namespace superconnect

#endif
