#include "win/windows_receiver_server.hpp"

#ifdef _WIN32

#include <algorithm>
#include <array>
#include <chrono>
#include <optional>
#include <utility>

namespace superconnect {

WindowsReceiverServer::WindowsReceiverServer(
    std::string peerId,
    std::string deviceName,
    ReceiverCaps caps,
    std::uint64_t authorizedCapabilities,
    capability_intent_profile_v2_wire::CapabilityIntentProfileV2Axes
        capabilityIntentProductProfile,
    WindowsReceiverCallbacks callbacks,
    std::shared_ptr<ReceiverAuthenticator> authenticator,
    ListenerGate listenerGate
) : peerId_(std::move(peerId)),
    deviceName_(std::move(deviceName)),
    caps_(caps),
    authorizedCapabilities_(authorizedCapabilities),
    capabilityIntentProductProfile_(capabilityIntentProductProfile),
    callbacks_(std::move(callbacks)),
    authenticator_(std::move(authenticator)),
    listenerGate_(std::move(listenerGate)),
    admission_(kMaxPendingOwners) {}

WindowsReceiverServer::~WindowsReceiverServer() {
    stop();
}

bool WindowsReceiverServer::request_keyframe(std::uint64_t generation) {
    std::shared_ptr<ReceiverSession> session;
    {
        std::scoped_lock lock(sessionMutex_);
        if (generation == 0 || generation != readyGeneration_.load()) return false;
        session = session_;
    }
    return session && session->request_keyframe();
}

bool WindowsReceiverServer::complete_media_recovery(
    std::uint64_t generation,
    const ReceiverMediaRecoveryIdentity& identity,
    ReceiverMediaRecoveryStage stage
) {
    std::shared_ptr<ReceiverSession> session;
    {
        std::scoped_lock lock(sessionMutex_);
        if (generation == 0 || generation != readyGeneration_.load() || !session_)
            return false;
        session = session_;
    }
    if (session->complete_media_recovery(identity, stage)) return true;
    // A failed reliable admission must end this peer on the network thread.
    // A late worker must never stop a replacement connection.
    std::scoped_lock lock(sessionMutex_);
    if (session_ == session && readyGeneration_.load() == generation)
        stopPeerOwner_.store(generation);
    return false;
}

void WindowsReceiverServer::publish_receiver_progress(
    std::uint64_t generation,
    std::uint64_t decoderGeneration,
    const ScReceiverProgressSnapshotV1& snapshot,
    bool awaitingKeyframe
) {
    std::shared_ptr<ReceiverSession> session;
    {
        std::scoped_lock lock(sessionMutex_);
        session = session_;
    }
    if (!session) return;
    static_cast<void>(session->publish_receiver_progress(
        generation, decoderGeneration, snapshot, awaitingKeyframe
    ));
}

bool WindowsReceiverServer::connected() const noexcept {
    std::shared_ptr<ReceiverSession> session;
    {
        std::scoped_lock lock(sessionMutex_);
        session = session_;
    }
    return session && session->state() == ReceiverSessionState::ready;
}

std::optional<std::uint64_t> WindowsReceiverServer::ready_generation() const noexcept {
    const auto generation = readyGeneration_.load();
    return generation == 0 ? std::nullopt : std::optional<std::uint64_t>(generation);
}

void WindowsReceiverServer::run_client(
    ScTransportStreamHandleV1* stream,
    const ScTransportEndpointV1& remote,
    std::uint64_t owner
) {
    if (!begin_admission(owner)) {
        log("connection rejected by Rust admission core");
        return;
    }
    const bool loopback = is_loopback(remote);
    present(ReceiverPresentationFact::admissionAccepted, owner);
    log(loopback ? "loopback client connected; authentication required"
                 : "LAN client connected; authentication required");
    auto sessionHandshakeTimer = std::make_shared<ReceiverSessionHandshakeTimer>();
    std::optional<ReceiverSessionTimerContext> sessionHandshakeTimerContext;
    std::shared_ptr<ReceiverSession> session;
    bool admissionReleasedBySession = false;
    bool becameReady = false;
    const auto networkOwner = std::this_thread::get_id();
    auto closingPeer = std::make_shared<std::atomic<bool>>(false);
    ReceiverSessionCallbacks sessionCallbacks{
        .send = [this, stream, owner, networkOwner, closingPeer](
                    std::vector<std::uint8_t> bytes, bool replaceable) {
            if (closingPeer->load()) {
                // Only the serial close() call may send BYE. Hook/UI sends must
                // neither block on the writer nor append input after that fence.
                if (std::this_thread::get_id() != networkOwner) return false;
                return send_reliable_and_wait(stream, std::move(bytes), owner, owner);
            }
            return enqueue(
                stream, std::move(bytes),
                replaceable ? OutboundClass::pointerMotion : OutboundClass::reliable
            );
        },
        .sendReceiverProgress = [this, stream](std::vector<std::uint8_t> bytes) {
            return enqueue(
                stream, std::move(bytes), OutboundClass::receiverProgress
            );
        },
        .sendFinalAckAndWait = [this, stream](
            std::vector<std::uint8_t> bytes,
            std::uint64_t operation,
            std::uint64_t generation
        ) {
            return send_reliable_and_wait(
                stream, std::move(bytes), operation, generation);
        },
        .onVideoConfig = [this, owner](const VideoConfig& config) {
            present(
                ReceiverPresentationFact::mediaConfigured,
                owner,
                static_cast<std::uint32_t>(config.width),
                static_cast<std::uint32_t>(config.height)
            );
            if (callbacks_.onVideoConfig) callbacks_.onVideoConfig(owner, config);
        },
        .onVideoFrame = [this, owner](const ReceivedVideoAccessUnitView& accessUnit) {
            if (callbacks_.onVideoFrame) {
                callbacks_.onVideoFrame(
                    owner,
                    {accessUnit.payload.begin(), accessUnit.payload.end()},
                    accessUnit.keyframe,
                    accessUnit.sourceFrameId,
                    accessUnit.streamEpoch
                );
            }
        },
        .onRecoveryAnchor = [this, owner](const ReceiverMediaRecoveryIdentity& identity) {
            const auto result = callbacks_.onRecoveryAnchor
                ? callbacks_.onRecoveryAnchor(owner, identity)
                : ReceiverMediaRecoveryArmResult::rejected;
            if (result == ReceiverMediaRecoveryArmResult::armed
                && callbacks_.onPresentation) {
                callbacks_.onPresentation({
                    .fact = ReceiverPresentationFact::mediaRecoveryStarted,
                    .generation = owner,
                    .reason = ReceiverPresentationReason::decoderBacklog,
                });
            }
            return result;
        },
        .onState = [this, owner](ReceiverSessionState state) {
            switch (state) {
            case ReceiverSessionState::waitingHello:
            case ReceiverSessionState::authenticating:
                present(ReceiverPresentationFact::sessionAuthenticating, owner);
                break;
            case ReceiverSessionState::ready:
                break;
            case ReceiverSessionState::closed:
                present(ReceiverPresentationFact::sessionClosed, owner);
                break;
            case ReceiverSessionState::failed:
                present(ReceiverPresentationFact::sessionFailed, owner);
                break;
            }
        },
        .onReady = [this, owner, &becameReady] {
            if (becameReady) return;
            becameReady = true;
            readyGeneration_ = owner;
            present(ReceiverPresentationFact::sessionReady, owner);
        },
        .onLog = [this](std::string message) { log(std::move(message)); },
        .onPairingPrompt = [
            this, owner, sessionHandshakeTimer, &sessionHandshakeTimerContext
        ] {
            if (!pairing_prompt(owner)) return false;
            if (!sessionHandshakeTimerContext
                || sessionHandshakeTimerContext->generation != owner
                || timerOwner_ != owner
                || timerToken_ == 0
                || timerDeadline_ == ReceiverSessionHandshakeTimer::Clock::time_point{}
                || !sessionHandshakeTimer->extend_to_deadline(
                    *sessionHandshakeTimerContext, timerDeadline_)) {
                log("pairing consent has no matching Session handshake timer; closing");
                return false;
            }
            WindowsPairingWindow window{
                timerDeadline_, [this, owner, token = timerToken_] {
                    return !listenerStop_.stop_requested() && clientOwner_.load() == owner
                        && stopPeerOwner_.load() != owner
                        && timerOwner_ == owner && timerToken_ == token;
                },
            };
            if (!window.valid()) return false;
            if (callbacks_.onPairingWindow) callbacks_.onPairingWindow(std::move(window));
            return true;
        },
        .onAuthenticationReady = [this, owner, &session] {
            if (!claim_admission(owner)) return std::optional<std::uint64_t>{};
            std::scoped_lock lock(sessionMutex_);
            session_ = session;
            return std::optional<std::uint64_t>{owner};
        },
        .onReleaseAdmission = [this, owner, &admissionReleasedBySession](std::uint64_t claim) {
            if (claim != owner) {
                log("Rust session returned mismatched admission claim; closing");
                shutdown_stream(clientStream_.load());
                return;
            }
            release_admission(owner);
            admissionReleasedBySession = true;
        },
        .onCloseTransport = [this, stream] {
            flush_for(stream);
            shutdown_stream(stream);
        },
        .onCapabilityBinding = [this, owner, stream](const ReceiverCapabilityBinding& binding) {
            {
                std::scoped_lock lock(sessionMutex_);
                controlBindingOwner_ = owner;
                controlBindingStream_ = stream;
                controlBinding_ = binding;
            }
            present(
                ReceiverPresentationFact::capabilityCommitted,
                owner,
                static_cast<std::uint32_t>(binding.projection)
            );
            return true;
        },
        .onEnrollmentDecision = [this, owner](bool approved) {
            present(
                approved ? ReceiverPresentationFact::admissionApproved
                         : ReceiverPresentationFact::admissionRejected,
                owner
            );
        },
        .onArmHandshakeTimer = [
            sessionHandshakeTimer, &sessionHandshakeTimerContext
        ](ReceiverSessionTimerContext context) {
            if (!sessionHandshakeTimer->arm(context)) {
                sessionHandshakeTimerContext.reset();
                return false;
            }
            sessionHandshakeTimerContext = context;
            return true;
        },
        .onCancelHandshakeTimer = [
            sessionHandshakeTimer, &sessionHandshakeTimerContext
        ](ReceiverSessionTimerContext context) {
            sessionHandshakeTimer->cancel(context);
            if (sessionHandshakeTimerContext
                && *sessionHandshakeTimerContext == context) {
                sessionHandshakeTimerContext.reset();
            }
        },
    };
    session = std::make_shared<ReceiverSession>(
        peerId_, deviceName_, caps_, windows_receiver_tcp_trusted_local(loopback), owner, authorizedCapabilities_,
        capabilityIntentProductProfile_,
        std::move(sessionCallbacks), authenticator_
    );
    if (session->state() == ReceiverSessionState::failed) {
        release_admission(owner);
        shutdown_stream(stream);
        return;
    }

    std::array<std::uint8_t, 64 * 1024> buffer{};
    while (running_) {
        if (stopPeerOwner_.load() == owner || listenerStop_.stop_requested()) {
            closingPeer->store(true);
            session->close();
            break;
        }
        if (const auto fired = sessionHandshakeTimer->take_expired()) {
            session->handshake_timer_fired(*fired);
            if (session->state() == ReceiverSessionState::failed
                || session->state() == ReceiverSessionState::closed) {
                break;
            }
        }
        if (session->state() != ReceiverSessionState::ready && handshake_timed_out(owner)) {
            break;
        }
        std::size_t received = 0;
        const auto readStatus = sc_transport_stream_read_v1(
            stream, buffer.data(), buffer.size(), &received);
        // A cancellation arriving during the bounded read poll takes precedence over data.
        if (stopPeerOwner_.load() == owner || listenerStop_.stop_requested())
            continue;
        if (readStatus == SC_TRANSPORT_TIMEOUT || readStatus == SC_TRANSPORT_WOULD_BLOCK) {
            if (const auto fired = sessionHandshakeTimer->take_expired()) {
                session->handshake_timer_fired(*fired);
                if (session->state() == ReceiverSessionState::failed
                    || session->state() == ReceiverSessionState::closed) {
                    break;
                }
            }
            if (session->state() != ReceiverSessionState::ready
                && handshake_timed_out(owner)) {
                break;
            }
            continue;
        }
        if (readStatus != SC_TRANSPORT_OK) break;
        if (received == 0) break;
        session->ingest(std::span(buffer.data(), received));
        if (session->state() == ReceiverSessionState::failed
            || session->state() == ReceiverSessionState::closed) {
            break;
        }
    }
    sessionHandshakeTimer->close();
    session->transport_closed();
    flush_for(stream);
    if (!admissionReleasedBySession) release_admission(owner);
    if (becameReady) {
        std::uint64_t expected = owner;
        static_cast<void>(readyGeneration_.compare_exchange_strong(expected, 0));
        if (callbacks_.onDisconnected) callbacks_.onDisconnected(owner);
    }
    {
        std::scoped_lock lock(sessionMutex_);
        if (session_ == session) session_.reset();
        if (controlBindingOwner_ == owner) {
            controlBinding_.reset();
            controlBindingOwner_ = 0;
            controlBindingStream_ = nullptr;
        }
    }
}

bool WindowsReceiverServer::is_loopback(const ScTransportEndpointV1& address) {
    if (address.family == SC_TRANSPORT_FAMILY_IPV4) return address.address[0] == 127;
    if (address.family != SC_TRANSPORT_FAMILY_IPV6) return false;
    bool ipv6Loopback = address.address[15] == 1;
    for (std::size_t index = 0; index < 15 && ipv6Loopback; ++index) {
        ipv6Loopback = address.address[index] == 0;
    }
    if (ipv6Loopback) return true;
    bool ipv4Mapped = address.address[10] == 0xff && address.address[11] == 0xff;
    for (std::size_t index = 0; index < 10 && ipv4Mapped; ++index) {
        ipv4Mapped = address.address[index] == 0;
    }
    return ipv4Mapped && address.address[12] == 127;
}

void WindowsReceiverServer::log(std::string message) const {
    if (callbacks_.onLog) callbacks_.onLog(std::move(message));
}

void WindowsReceiverServer::present(
    ReceiverPresentationFact fact,
    std::uint64_t generation,
    std::uint32_t first,
    std::uint32_t second,
    bool flag
) const {
    if (callbacks_.onPresentation) {
        callbacks_.onPresentation({fact, generation, first, second, flag});
    }
}

}  // namespace superconnect

#endif
