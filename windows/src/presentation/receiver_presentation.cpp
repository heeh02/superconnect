#include "presentation/receiver_presentation.hpp"

namespace superconnect {

bool ReceiverPresentationSnapshot::can_begin_input() const noexcept {
    return inputReturnSupported && generation != 0 && anchorDecoded
        && input == ReceiverInputState::local
        && (phase == ReceiverPhase::streaming
            || phase == ReceiverPhase::recovering
            || phase == ReceiverPhase::degraded);
}

bool ReceiverPresentationSnapshot::right_alt_hint_visible() const noexcept {
    // Capability alone does not mean this view-only session owns remote input.
    return inputReturnSupported && input == ReceiverInputState::remote;
}

bool ReceiverPresentationSnapshot::shows_video() const noexcept {
    return generation != 0 && anchorDecoded
        && phase != ReceiverPhase::idle
        && phase != ReceiverPhase::listening
        && phase != ReceiverPhase::failed;
}

ReceiverPresentationCopy receiver_presentation_copy(
    const ReceiverPresentationSnapshot& snapshot
) noexcept {
    ReceiverPresentationCopy copy;
    switch (snapshot.phase) {
    case ReceiverPhase::idle:
        copy = {L"Idle", L"Receiver starting",
                L"The receiver core is ready to start listening.", L"Please wait", L""};
        break;
    case ReceiverPhase::listening:
        copy = {L"Listening", L"Ready for a nearby Mac",
                L"Connect over the same network or a direct cable.", L"Waiting automatically", L""};
        break;
    case ReceiverPhase::authenticating:
        copy = {L"Authenticating", L"Securing the connection",
                L"Verifying the device and pairing identity.", L"Please wait", L""};
        break;
    case ReceiverPhase::awaitingApproval:
        copy = {L"Awaiting approval", L"Approve this device",
                L"Only allow a Mac you recognize.", L"Review pairing request", L""};
        break;
    case ReceiverPhase::preparingMedia:
        copy = {L"Preparing media", L"Preparing collaboration",
                L"Capabilities are committed; the picture is starting.", L"Please wait", L""};
        break;
    case ReceiverPhase::awaitingAnchor:
        copy = {L"Awaiting anchor", L"Waiting for the first picture",
                L"The decoder is ready and requires a fresh anchor frame.", L"Please wait", L""};
        break;
    case ReceiverPhase::streaming:
        copy = {L"Streaming", L"Casting is live",
                L"Picture and input are synchronized with the connected Mac.",
                snapshot.can_begin_input() ? L"Control this Mac" : L"Connected", L""};
        break;
    case ReceiverPhase::recovering:
        copy = {L"Recovering", L"Restoring the session",
                L"Keeping the latest usable picture while recovery completes.",
                snapshot.can_begin_input() ? L"Control this Mac" : L"Recovering", L""};
        break;
    case ReceiverPhase::degraded:
        copy = {L"Degraded", L"Connected with a fallback",
                snapshot.detail == ReceiverPresentationDetail::inputFailure
                    ? L"Video continues, but remote input returned to Windows."
                    : L"Software video fallback is active; latency may be higher.",
                snapshot.can_begin_input() ? L"Control this Mac" : L"Connected", L""};
        break;
    case ReceiverPhase::failed:
        copy = {L"Failed", L"Receiver unavailable",
                L"The receiver failed closed. Restart after checking the connection.",
                L"Unavailable", L""};
        break;
    }
    if (snapshot.input == ReceiverInputState::arming) {
        copy.action = L"Starting input capture…";
    } else if (snapshot.input == ReceiverInputState::remote) {
        copy.action = L"Right Alt returns control to Windows";
    } else if (snapshot.input == ReceiverInputState::releasing) {
        copy.action = L"Returning control to Windows…";
    }
    if (snapshot.phase == ReceiverPhase::streaming) {
        switch (snapshot.projection) {
        case ReceiverProjectionMode::extend:
            copy.detail = L"This display extends the connected Mac workspace.";
            break;
        case ReceiverProjectionMode::mirror:
            copy.detail = L"This display mirrors the connected Mac workspace.";
            break;
        case ReceiverProjectionMode::primary:
            copy.detail = L"This display is the selected primary Mac surface.";
            break;
        }
    }
    if (snapshot.detail == ReceiverPresentationDetail::approvalRejected) {
        copy.detail = L"Pairing was declined. The receiver is still listening.";
    } else if (snapshot.detail == ReceiverPresentationDetail::listenerRetry) {
        copy.detail = L"The TCP listener is unavailable and will retry automatically.";
    }
    copy.footer = snapshot.right_alt_hint_visible()
        ? L"F11  Full screen     ·     Right Alt  Exit remote control"
        : L"F11  Full screen";
    return copy;
}

}  // namespace superconnect
