#pragma once

#include <cstdint>

namespace superconnect {

// Values intentionally match superconnect_receiver_presentation.h. The platform layer is a
// typed DTO/copy boundary; the Rust core is the sole owner of presentation transitions.
enum class ReceiverPhase : std::uint32_t {
    idle = 1,
    listening = 2,
    authenticating = 3,
    awaitingApproval = 4,
    preparingMedia = 5,
    awaitingAnchor = 6,
    streaming = 7,
    recovering = 8,
    degraded = 9,
    failed = 10,
};

enum class ReceiverInputState : std::uint32_t {
    unavailable = 0,
    local = 1,
    arming = 2,
    remote = 3,
    releasing = 4,
};

enum class ReceiverProjectionMode : std::uint32_t {
    extend = 1,
    mirror = 2,
    primary = 3,
};

enum class ReceiverPresentationTone : std::uint32_t {
    neutral = 1,
    busy = 2,
    waiting = 3,
    success = 4,
    failure = 5,
};

enum class ReceiverPresentationReason : std::uint32_t {
    none = 0,
    wirelessEndpointChanged = 1,
    listenerRetry = 2,
    listenerBindFailed = 3,
    decoderBacklog = 4,
    decoderInputFailure = 5,
    decoderFatal = 6,
    decoderRebuildFailed = 7,
    udpFallback = 8,
    sessionClosed = 9,
    sessionFailed = 10,
    softwareVideoPath = 11,
    inputFailure = 12,
    approvalRejected = 13,
};

enum class ReceiverPresentationAction : std::uint32_t {
    none = 0,
    rebindWirelessListener = 1,
    retryListener = 2,
    requestAnchor = 3,
    rebuildDecoderAndRequestAnchor = 4,
    fallBackToReliableTransport = 5,
    resumeListening = 6,
};

// Native copy/inspector category derived from the core's typed phase/reason/action snapshot.
// It owns no transition and commands no side effect.
enum class ReceiverPresentationDetail : std::uint8_t {
    startingListener,
    readyForConnection,
    listenerRetry,
    authenticating,
    awaitingApproval,
    approvalRejected,
    negotiatingCapabilities,
    preparingMedia,
    awaitingAnchor,
    streaming,
    recoveringMedia,
    softwareVideoPath,
    listenerFailure,
    sessionFailure,
    mediaFailure,
    inputFailure,
};

enum class ReceiverPresentationProgressPhase : std::uint32_t {
    awaitingAnchor = 1,
    active = 2,
    recovering = 3,
    fatal = 4,
};

enum class ReceiverPresentationBottleneck : std::uint32_t {
    none = 0,
    awaitingAnchor = 1,
    decoderSubmit = 2,
    decoderOutput = 3,
    renderCalled = 4,
    presented = 5,
    fatal = 6,
};

enum class ReceiverPresentationFatalReason : std::uint32_t {
    none = 0,
    decoder = 1,
    renderer = 2,
    surface = 3,
    internal = 4,
};

enum class ReceiverPresentationFact : std::uint32_t {
    listenerBinding,
    listenerListening,
    listenerRebinding,
    listenerRetryScheduled,
    listenerFailed,
    admissionAccepted,
    admissionAwaitingApproval,
    admissionApproved,
    admissionRejected,
    sessionAuthenticating,
    capabilityCommitted,
    sessionReady,
    sessionClosed,
    sessionFailed,
    mediaConfigured,
    mediaAwaitingAnchor,
    mediaAnchorDecoded,
    mediaAnchorPresented,
    mediaRecoveryStarted,
    mediaHealthy,
    mediaDegraded,
    mediaFailed,
    mediaProgress,
    inputLocal,
    inputArming,
    inputRemote,
    inputReleasing,
    inputUnavailable,
    inputFailed,
};

struct ReceiverPresentationEvent {
    ReceiverPresentationFact fact = ReceiverPresentationFact::listenerBinding;
    std::uint64_t generation = 0;
    std::uint32_t first = 0;
    std::uint32_t second = 0;
    bool flag = false;
    std::uint32_t third = 0;
    std::uint64_t revision = 0;
    ReceiverPresentationReason reason = ReceiverPresentationReason::none;
};

struct ReceiverPresentationSnapshot {
    ReceiverPhase phase = ReceiverPhase::idle;
    ReceiverInputState input = ReceiverInputState::unavailable;
    ReceiverPresentationTone tone = ReceiverPresentationTone::neutral;
    ReceiverPresentationDetail detail = ReceiverPresentationDetail::startingListener;
    ReceiverPresentationReason reason = ReceiverPresentationReason::none;
    ReceiverPresentationAction action = ReceiverPresentationAction::none;
    ReceiverPresentationReason noticeReason = ReceiverPresentationReason::none;
    ReceiverPresentationAction noticeAction = ReceiverPresentationAction::none;
    ReceiverProjectionMode projection = ReceiverProjectionMode::extend;
    ReceiverPresentationProgressPhase mediaProgress =
        ReceiverPresentationProgressPhase::awaitingAnchor;
    ReceiverPresentationBottleneck mediaBottleneck =
        ReceiverPresentationBottleneck::awaitingAnchor;
    ReceiverPresentationFatalReason mediaFatalReason =
        ReceiverPresentationFatalReason::none;
    std::uint64_t generation = 0;
    std::uint64_t progressRevision = 0;
    std::uint32_t retryDelayMs = 0;
    std::uint32_t videoWidth = 0;
    std::uint32_t videoHeight = 0;
    bool listenerReady = false;
    bool anchorDecoded = false;
    bool anchorPresented = false;
    bool zeroCopyVideo = false;
    bool outputPathKnown = false;
    bool softwareVideoPath = false;
    bool inputReturnSupported = false;

    [[nodiscard]] bool can_begin_input() const noexcept;
    [[nodiscard]] bool right_alt_hint_visible() const noexcept;
    [[nodiscard]] bool shows_video() const noexcept;
};

struct ReceiverPresentationCopy {
    const wchar_t* phase = L"";
    const wchar_t* headline = L"";
    const wchar_t* detail = L"";
    const wchar_t* action = L"";
    const wchar_t* footer = L"";
};

[[nodiscard]] ReceiverPresentationCopy receiver_presentation_copy(
    const ReceiverPresentationSnapshot& snapshot
) noexcept;

}  // namespace superconnect
