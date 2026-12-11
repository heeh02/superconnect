#include "core/rust_receiver_presentation.hpp"

namespace superconnect {
namespace {

constexpr std::uint32_t kKnownSnapshotFlags =
    SC_RECEIVER_PRESENTATION_FLAG_LISTENER_READY
    | SC_RECEIVER_PRESENTATION_FLAG_ANCHOR_DECODED
    | SC_RECEIVER_PRESENTATION_FLAG_ANCHOR_PRESENTED
    | SC_RECEIVER_PRESENTATION_FLAG_SHOWS_VIDEO
    | SC_RECEIVER_PRESENTATION_FLAG_OUTPUT_PATH_KNOWN
    | SC_RECEIVER_PRESENTATION_FLAG_SOFTWARE_VIDEO_PATH
    | SC_RECEIVER_PRESENTATION_FLAG_INPUT_RETURN_SUPPORTED;

std::uint32_t event_type(ReceiverPresentationFact fact) noexcept {
    switch (fact) {
    case ReceiverPresentationFact::listenerBinding:
        return SC_RECEIVER_PRESENTATION_EVENT_LISTENER_STARTING;
    case ReceiverPresentationFact::listenerListening:
        return SC_RECEIVER_PRESENTATION_EVENT_LISTENER_LISTENING;
    case ReceiverPresentationFact::listenerRebinding:
        return SC_RECEIVER_PRESENTATION_EVENT_LISTENER_REBINDING;
    case ReceiverPresentationFact::listenerRetryScheduled:
        return SC_RECEIVER_PRESENTATION_EVENT_LISTENER_RETRY_SCHEDULED;
    case ReceiverPresentationFact::listenerFailed:
        return SC_RECEIVER_PRESENTATION_EVENT_LISTENER_FAILED;
    case ReceiverPresentationFact::admissionAccepted:
        return SC_RECEIVER_PRESENTATION_EVENT_ADMISSION_ACCEPTED;
    case ReceiverPresentationFact::admissionAwaitingApproval:
        return SC_RECEIVER_PRESENTATION_EVENT_ADMISSION_AWAITING_APPROVAL;
    case ReceiverPresentationFact::admissionApproved:
    case ReceiverPresentationFact::sessionAuthenticating:
        return SC_RECEIVER_PRESENTATION_EVENT_ADMISSION_AUTHENTICATED;
    case ReceiverPresentationFact::admissionRejected:
        return SC_RECEIVER_PRESENTATION_EVENT_ADMISSION_REJECTED;
    case ReceiverPresentationFact::capabilityCommitted:
        return SC_RECEIVER_PRESENTATION_EVENT_CAPABILITY_COMMITTED;
    case ReceiverPresentationFact::sessionReady:
        return SC_RECEIVER_PRESENTATION_EVENT_SESSION_READY;
    case ReceiverPresentationFact::sessionClosed:
        return SC_RECEIVER_PRESENTATION_EVENT_SESSION_CLOSED;
    case ReceiverPresentationFact::sessionFailed:
        return SC_RECEIVER_PRESENTATION_EVENT_SESSION_FAILED;
    case ReceiverPresentationFact::mediaConfigured:
        return SC_RECEIVER_PRESENTATION_EVENT_MEDIA_CONFIGURED;
    case ReceiverPresentationFact::mediaAwaitingAnchor:
        return SC_RECEIVER_PRESENTATION_EVENT_MEDIA_AWAITING_ANCHOR;
    case ReceiverPresentationFact::mediaAnchorDecoded:
        return SC_RECEIVER_PRESENTATION_EVENT_MEDIA_ANCHOR_DECODED;
    case ReceiverPresentationFact::mediaAnchorPresented:
        return SC_RECEIVER_PRESENTATION_EVENT_MEDIA_ANCHOR_PRESENTED;
    case ReceiverPresentationFact::mediaRecoveryStarted:
        return SC_RECEIVER_PRESENTATION_EVENT_MEDIA_RECOVERY_STARTED;
    case ReceiverPresentationFact::mediaHealthy:
        return SC_RECEIVER_PRESENTATION_EVENT_MEDIA_HEALTHY;
    case ReceiverPresentationFact::mediaDegraded:
        return SC_RECEIVER_PRESENTATION_EVENT_MEDIA_DEGRADED;
    case ReceiverPresentationFact::mediaFailed:
        return SC_RECEIVER_PRESENTATION_EVENT_MEDIA_FAILED;
    case ReceiverPresentationFact::mediaProgress:
        return SC_RECEIVER_PRESENTATION_EVENT_MEDIA_PROGRESS;
    case ReceiverPresentationFact::inputLocal:
        return SC_RECEIVER_PRESENTATION_EVENT_INPUT_LOCAL;
    case ReceiverPresentationFact::inputArming:
        return SC_RECEIVER_PRESENTATION_EVENT_INPUT_ARMING;
    case ReceiverPresentationFact::inputRemote:
        return SC_RECEIVER_PRESENTATION_EVENT_INPUT_REMOTE;
    case ReceiverPresentationFact::inputReleasing:
        return SC_RECEIVER_PRESENTATION_EVENT_INPUT_RELEASING;
    case ReceiverPresentationFact::inputUnavailable:
        return SC_RECEIVER_PRESENTATION_EVENT_INPUT_UNAVAILABLE;
    case ReceiverPresentationFact::inputFailed:
        return SC_RECEIVER_PRESENTATION_EVENT_INPUT_FAILED;
    }
    return 0;
}

ReceiverPresentationDetail detail_for(
    ReceiverPhase phase,
    ReceiverPresentationReason reason,
    bool listenerReady
) noexcept {
    switch (reason) {
    case ReceiverPresentationReason::approvalRejected:
        return ReceiverPresentationDetail::approvalRejected;
    case ReceiverPresentationReason::listenerRetry:
        return ReceiverPresentationDetail::listenerRetry;
    case ReceiverPresentationReason::listenerBindFailed:
        return ReceiverPresentationDetail::listenerFailure;
    case ReceiverPresentationReason::sessionClosed:
        return listenerReady ? ReceiverPresentationDetail::readyForConnection
                             : ReceiverPresentationDetail::listenerRetry;
    case ReceiverPresentationReason::sessionFailed:
        return ReceiverPresentationDetail::sessionFailure;
    case ReceiverPresentationReason::softwareVideoPath:
    case ReceiverPresentationReason::udpFallback:
        return ReceiverPresentationDetail::softwareVideoPath;
    case ReceiverPresentationReason::inputFailure:
        return ReceiverPresentationDetail::inputFailure;
    case ReceiverPresentationReason::decoderInputFailure:
    case ReceiverPresentationReason::decoderFatal:
    case ReceiverPresentationReason::decoderRebuildFailed:
        return phase == ReceiverPhase::failed
            ? ReceiverPresentationDetail::mediaFailure
            : ReceiverPresentationDetail::recoveringMedia;
    case ReceiverPresentationReason::wirelessEndpointChanged:
    case ReceiverPresentationReason::decoderBacklog:
    case ReceiverPresentationReason::none:
        break;
    }
    switch (phase) {
    case ReceiverPhase::idle: return ReceiverPresentationDetail::startingListener;
    case ReceiverPhase::listening:
        return listenerReady ? ReceiverPresentationDetail::readyForConnection
                             : ReceiverPresentationDetail::startingListener;
    case ReceiverPhase::authenticating: return ReceiverPresentationDetail::authenticating;
    case ReceiverPhase::awaitingApproval: return ReceiverPresentationDetail::awaitingApproval;
    case ReceiverPhase::preparingMedia:
        return ReceiverPresentationDetail::preparingMedia;
    case ReceiverPhase::awaitingAnchor: return ReceiverPresentationDetail::awaitingAnchor;
    case ReceiverPhase::streaming: return ReceiverPresentationDetail::streaming;
    case ReceiverPhase::recovering: return ReceiverPresentationDetail::recoveringMedia;
    case ReceiverPhase::degraded: return ReceiverPresentationDetail::softwareVideoPath;
    case ReceiverPhase::failed: return ReceiverPresentationDetail::sessionFailure;
    }
    return ReceiverPresentationDetail::sessionFailure;
}

bool valid_snapshot(const ScReceiverPresentationSnapshotV1& raw) noexcept {
    if (raw.struct_size != sizeof(raw) || raw.api_version != SC_API_VERSION_V1
        || raw.phase < SC_RECEIVER_PRESENTATION_PHASE_IDLE
        || raw.phase > SC_RECEIVER_PRESENTATION_PHASE_FAILED
        || raw.control > SC_RECEIVER_PRESENTATION_CONTROL_RELEASING
        || raw.tone < SC_RECEIVER_PRESENTATION_TONE_NEUTRAL
        || raw.tone > SC_RECEIVER_PRESENTATION_TONE_FAILURE
        || raw.reason > SC_RECEIVER_PRESENTATION_REASON_APPROVAL_REJECTED
        || raw.action > SC_RECEIVER_PRESENTATION_ACTION_RESUME_LISTENING
        || raw.notice_reason > SC_RECEIVER_PRESENTATION_REASON_APPROVAL_REJECTED
        || raw.notice_action > SC_RECEIVER_PRESENTATION_ACTION_RESUME_LISTENING
        || raw.projection < SC_RECEIVER_PRESENTATION_PROJECTION_EXTEND
        || raw.projection > SC_RECEIVER_PRESENTATION_PROJECTION_PRIMARY
        || raw.media_progress_phase < SC_RECEIVER_PROGRESS_PHASE_AWAITING_ANCHOR
        || raw.media_progress_phase > SC_RECEIVER_PROGRESS_PHASE_FATAL
        || raw.media_bottleneck > SC_RECEIVER_PROGRESS_BOTTLENECK_FATAL
        || raw.media_fatal_reason > SC_RECEIVER_PROGRESS_FATAL_INTERNAL
        || (raw.flags & ~kKnownSnapshotFlags) != 0 || raw.reserved != 0
        || raw.reserved_u64[0] != 0 || raw.reserved_u64[1] != 0
        || raw.reserved_u64[2] != 0) {
        return false;
    }
    return raw.media_progress_phase == SC_RECEIVER_PROGRESS_PHASE_FATAL
        ? raw.media_fatal_reason != 0
            && raw.media_bottleneck == SC_RECEIVER_PROGRESS_BOTTLENECK_FATAL
        : raw.media_fatal_reason == 0;
}

}  // namespace

RustReceiverPresentation::RustReceiverPresentation(bool inputReturnSupported) noexcept
    : RustReceiverPresentation(
        inputReturnSupported,
        inputReturnSupported ? ReceiverInputState::local
                             : ReceiverInputState::unavailable
    ) {}

RustReceiverPresentation::RustReceiverPresentation(
    bool inputReturnSupported,
    ReceiverInputState initialInput
) noexcept {
    ScReceiverPresentationConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.input_return_supported = inputReturnSupported ? 1U : 0U;
    config.initial_control = static_cast<std::uint32_t>(initialInput);
    if (sc_receiver_presentation_new_v1(&config, &handle_) != SC_OK
        || handle_ == nullptr || sc_windows_receiver_presentation_active_marker_v1() != 1
        || !refresh()) {
        fail_closed();
    }
}

RustReceiverPresentation::~RustReceiverPresentation() {
    close();
}

bool RustReceiverPresentation::available() const noexcept {
    return handle_ != nullptr && !failedClosed_
        && sc_windows_receiver_presentation_active_marker_v1() == 1;
}

ReceiverPresentationApplyResult RustReceiverPresentation::apply(
    const ReceiverPresentationEvent& input
) noexcept {
    ReceiverPresentationApplyResult result;
    if (!available()) return result;

    ScReceiverPresentationEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = event_type(input.fact);
    event.reason = static_cast<std::uint32_t>(input.reason);
    event.first = input.first;
    event.second = input.second;
    event.third = input.third;
    event.flags = input.flag ? SC_RECEIVER_PRESENTATION_EVENT_FLAG_PRIMARY : 0U;
    event.generation = input.generation;
    event.revision = input.revision;

    ScReceiverPresentationUpdateV1 update{};
    update.struct_size = sizeof(update);
    update.api_version = SC_API_VERSION_V1;
    if (event.type == 0
        || sc_receiver_presentation_apply_v1(handle_, &event, &update) != SC_OK
        || update.struct_size != sizeof(update)
        || update.api_version != SC_API_VERSION_V1
        || update.accepted > 1 || update.changed > 1 || update.reserved != 0
        || update.rejection > SC_RECEIVER_PRESENTATION_REJECT_STALE_PROGRESS_REVISION
        || (update.accepted != 0
            && update.rejection != SC_RECEIVER_PRESENTATION_REJECT_NONE)
        || (update.accepted == 0
            && update.rejection == SC_RECEIVER_PRESENTATION_REJECT_NONE)
        || (update.accepted == 0 && update.changed != 0)
        || !decode(update.snapshot)) {
        fail_closed();
        result.changed = true;
        return result;
    }
    result.accepted = update.accepted != 0;
    result.changed = update.changed != 0;
    result.rejection = update.rejection;
    return result;
}

bool RustReceiverPresentation::refresh() noexcept {
    if (handle_ == nullptr) return false;
    ScReceiverPresentationSnapshotV1 raw{};
    raw.struct_size = sizeof(raw);
    raw.api_version = SC_API_VERSION_V1;
    return sc_receiver_presentation_snapshot_v1(handle_, &raw) == SC_OK && decode(raw);
}

bool RustReceiverPresentation::decode(
    const ScReceiverPresentationSnapshotV1& raw
) noexcept {
    if (!valid_snapshot(raw)) return false;
    ReceiverPresentationSnapshot decoded{};
    decoded.phase = static_cast<ReceiverPhase>(raw.phase);
    decoded.input = static_cast<ReceiverInputState>(raw.control);
    decoded.tone = static_cast<ReceiverPresentationTone>(raw.tone);
    decoded.reason = static_cast<ReceiverPresentationReason>(raw.reason);
    decoded.action = static_cast<ReceiverPresentationAction>(raw.action);
    decoded.noticeReason = static_cast<ReceiverPresentationReason>(raw.notice_reason);
    decoded.noticeAction = static_cast<ReceiverPresentationAction>(raw.notice_action);
    decoded.projection = static_cast<ReceiverProjectionMode>(raw.projection);
    decoded.mediaProgress = static_cast<ReceiverPresentationProgressPhase>(
        raw.media_progress_phase
    );
    decoded.mediaBottleneck = static_cast<ReceiverPresentationBottleneck>(
        raw.media_bottleneck
    );
    decoded.mediaFatalReason = static_cast<ReceiverPresentationFatalReason>(
        raw.media_fatal_reason
    );
    decoded.generation = raw.generation;
    decoded.progressRevision = raw.progress_revision;
    decoded.videoWidth = raw.video_width;
    decoded.videoHeight = raw.video_height;
    decoded.retryDelayMs = raw.retry_delay_ms;
    decoded.listenerReady = (raw.flags & SC_RECEIVER_PRESENTATION_FLAG_LISTENER_READY) != 0;
    decoded.anchorDecoded = (raw.flags & SC_RECEIVER_PRESENTATION_FLAG_ANCHOR_DECODED) != 0;
    decoded.anchorPresented =
        (raw.flags & SC_RECEIVER_PRESENTATION_FLAG_ANCHOR_PRESENTED) != 0;
    decoded.outputPathKnown =
        (raw.flags & SC_RECEIVER_PRESENTATION_FLAG_OUTPUT_PATH_KNOWN) != 0;
    decoded.softwareVideoPath =
        (raw.flags & SC_RECEIVER_PRESENTATION_FLAG_SOFTWARE_VIDEO_PATH) != 0;
    decoded.zeroCopyVideo = decoded.outputPathKnown && !decoded.softwareVideoPath;
    decoded.inputReturnSupported =
        (raw.flags & SC_RECEIVER_PRESENTATION_FLAG_INPUT_RETURN_SUPPORTED) != 0;
    decoded.detail = detail_for(decoded.phase, decoded.reason, decoded.listenerReady);
    // Rust is authoritative for this derived invariant too; reject a corrupted ABI snapshot.
    const bool showsVideo = decoded.generation != 0 && decoded.anchorDecoded
        && decoded.phase != ReceiverPhase::idle
        && decoded.phase != ReceiverPhase::listening
        && decoded.phase != ReceiverPhase::failed;
    if (showsVideo != ((raw.flags & SC_RECEIVER_PRESENTATION_FLAG_SHOWS_VIDEO) != 0)) {
        return false;
    }
    snapshot_ = decoded;
    return true;
}

void RustReceiverPresentation::fail_closed() noexcept {
    failedClosed_ = true;
    snapshot_ = {};
    snapshot_.phase = ReceiverPhase::failed;
    snapshot_.tone = ReceiverPresentationTone::failure;
    snapshot_.reason = ReceiverPresentationReason::sessionFailed;
    snapshot_.detail = ReceiverPresentationDetail::sessionFailure;
}

void RustReceiverPresentation::close() noexcept {
    if (handle_ == nullptr) return;
    static_cast<void>(sc_receiver_presentation_free_v1(handle_));
    handle_ = nullptr;
}

}  // namespace superconnect

extern "C" SC_WINDOWS_RECEIVER_PRESENTATION_EXPORT std::uint32_t
sc_windows_receiver_presentation_active_marker_v1(void) {
    return 1;
}
