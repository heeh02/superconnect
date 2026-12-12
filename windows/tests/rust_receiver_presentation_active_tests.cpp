#include "core/rust_receiver_presentation.hpp"
#include "presentation/receiver_layout.hpp"
#include "win/windows_input_presentation.hpp"
#include "ReceiverPresentationVectors.generated.h"

#include <cstdlib>
#include <iostream>
#include <string_view>
#include <utility>

namespace {

using namespace superconnect;

static_assert(sizeof(ScReceiverPresentationConfigV1) == 24);
static_assert(sizeof(ScReceiverPresentationEventV1) == 64);
static_assert(sizeof(ScReceiverPresentationSnapshotV1) == 112);
static_assert(sizeof(ScReceiverPresentationUpdateV1) == 136);

bool require(bool condition, std::string_view message) {
    if (condition) return true;
    std::cerr << "FAIL: " << message << '\n';
    return false;
}

ReceiverPresentationEvent fact(ReceiverPresentationFact value,
    std::uint64_t generation = 0, std::uint32_t first = 0,
    std::uint32_t second = 0, bool flag = false,
    std::uint32_t third = 0, std::uint64_t revision = 0) {
    return {.fact = value, .generation = generation, .first = first, .second = second,
            .flag = flag, .third = third, .revision = revision};
}

ReceiverPresentationEvent progress(std::uint64_t generation, ReceiverPresentationProgressPhase phase,
    ReceiverPresentationBottleneck bottleneck,
    std::uint64_t revision
) {
    return fact(
        ReceiverPresentationFact::mediaProgress,
        generation,
        static_cast<std::uint32_t>(phase),
        static_cast<std::uint32_t>(bottleneck),
        false,
        phase == ReceiverPresentationProgressPhase::fatal
            ? static_cast<std::uint32_t>(ReceiverPresentationFatalReason::internal)
            : 0U,
        revision
    );
}

bool shared_vectors() {
    bool valid = true;
    for (const auto& trace : kSharedReceiverPresentationTraces) {
        RustReceiverPresentation model(true, ReceiverInputState::unavailable);
        valid &= require(model.available(), "shared trace Rust owner unavailable");
        for (std::size_t index = 0; index < trace.stepCount; ++index) {
            valid &= require(
                model.apply(trace.steps[index].event).accepted
                    == trace.steps[index].accepted,
                trace.name
            );
        }
        const auto& actual = model.snapshot();
        const auto& expected = trace.expected;
        valid &= require(actual.phase == expected.phase, trace.name);
        valid &= require(actual.input == expected.control, trace.name);
        valid &= require(actual.tone == expected.tone, trace.name);
        valid &= require(actual.reason == expected.reason, trace.name);
        valid &= require(actual.action == expected.action, trace.name);
        valid &= require(actual.noticeReason == expected.noticeReason, trace.name);
        valid &= require(actual.noticeAction == expected.noticeAction, trace.name);
        valid &= require(actual.generation == expected.generation, trace.name);
        valid &= require(actual.videoWidth == expected.videoWidth, trace.name);
        valid &= require(actual.videoHeight == expected.videoHeight, trace.name);
        valid &= require(actual.listenerReady == expected.listenerReady, trace.name);
        valid &= require(actual.anchorDecoded == expected.anchorDecoded, trace.name);
        valid &= require(actual.anchorPresented == expected.anchorPresented, trace.name);
        valid &= require(actual.shows_video() == expected.showsVideo, trace.name);
    }
    return valid;
}

bool extended_active_semantics() {
    RustReceiverPresentation model(true, ReceiverInputState::unavailable);
    bool valid = require(model.available(), "extended Rust owner unavailable");
    valid &= require(
        model.apply(fact(ReceiverPresentationFact::listenerRetryScheduled, 0, 500)).accepted,
        "listener retry rejected"
    );
    valid &= require(
        model.snapshot().phase == ReceiverPhase::recovering
            && model.snapshot().retryDelayMs == 500
            && model.snapshot().detail == ReceiverPresentationDetail::listenerRetry
            && model.snapshot().reason == ReceiverPresentationReason::listenerRetry
            && model.snapshot().action == ReceiverPresentationAction::retryListener,
        "listener retry projection changed"
    );
    valid &= require(model.apply(fact(ReceiverPresentationFact::listenerListening)).accepted, "listener ready rejected");
    valid &= require(model.apply(fact(ReceiverPresentationFact::admissionAccepted, 3)).accepted, "approval admission rejected");
    valid &= require(model.apply(
        fact(ReceiverPresentationFact::admissionAwaitingApproval, 3)).accepted,
        "approval wait rejected");
    valid &= require(model.apply(fact(ReceiverPresentationFact::admissionRejected, 3)).accepted, "approval rejection fact rejected");
    valid &= require(
        model.snapshot().phase == ReceiverPhase::listening
            && model.snapshot().generation == 0
            && model.snapshot().detail == ReceiverPresentationDetail::approvalRejected
            && model.snapshot().reason == ReceiverPresentationReason::approvalRejected
            && model.snapshot().action == ReceiverPresentationAction::resumeListening,
        "approval rejection did not resume the ready listener"
    );

    valid &= require(model.apply(fact(ReceiverPresentationFact::admissionAccepted, 41)).accepted, "media admission rejected");
    valid &= require(model.apply(fact(
        ReceiverPresentationFact::capabilityCommitted,
        41,
        static_cast<std::uint32_t>(ReceiverProjectionMode::mirror))).accepted,
        "capability commit rejected");
    valid &= require(
        model.snapshot().phase == ReceiverPhase::preparingMedia
            && model.snapshot().projection == ReceiverProjectionMode::mirror,
        "capability projection changed"
    );
    valid &= require(model.apply(fact(ReceiverPresentationFact::sessionReady, 41)).accepted, "session ready rejected");
    valid &= require(model.apply(
        fact(ReceiverPresentationFact::mediaConfigured, 41, 2880, 1920)).accepted,
        "media configuration rejected");
    valid &= require(model.apply(progress(
        41,
        ReceiverPresentationProgressPhase::awaitingAnchor,
        ReceiverPresentationBottleneck::decoderSubmit,
        2)).accepted, "typed media progress rejected");
    valid &= require(
        model.snapshot().progressRevision == 2
            && model.snapshot().mediaBottleneck
                == ReceiverPresentationBottleneck::decoderSubmit,
        "typed media progress was not retained"
    );
    const auto stale = model.apply(progress(
        41,
        ReceiverPresentationProgressPhase::active,
        ReceiverPresentationBottleneck::none,
        1));
    valid &= require(
        !stale.accepted
            && stale.rejection == SC_RECEIVER_PRESENTATION_REJECT_STALE_PROGRESS_REVISION
            && model.snapshot().phase == ReceiverPhase::awaitingAnchor
            && model.snapshot().progressRevision == 2,
        "stale media revision did not fail closed without mutation"
    );
    valid &= require(model.apply(progress(
        41,
        ReceiverPresentationProgressPhase::active,
        ReceiverPresentationBottleneck::renderCalled,
        3)).accepted, "active media progress rejected");
    valid &= require(model.apply(fact(ReceiverPresentationFact::inputLocal, 41)).accepted, "local input fact rejected");
    valid &= require(model.snapshot().shows_video() && model.snapshot().can_begin_input(), "active anchor did not enable local input");
    for (const auto [event, state] : {
            std::pair{ReceiverPresentationFact::inputArming, ReceiverInputState::arming},
            std::pair{ReceiverPresentationFact::inputRemote, ReceiverInputState::remote},
            std::pair{ReceiverPresentationFact::inputReleasing, ReceiverInputState::releasing},
            std::pair{ReceiverPresentationFact::inputLocal, ReceiverInputState::local},
        }) {
        valid &= require(model.apply(fact(event, 41)).accepted
                             && model.snapshot().input == state,
                         "input ownership transition changed");
    }
    valid &= require(model.apply(
        fact(ReceiverPresentationFact::mediaHealthy, 41, 0, 0, true)).accepted,
        "healthy output-path fact rejected");
    valid &= require(model.snapshot().outputPathKnown && model.snapshot().zeroCopyVideo, "zero-copy output state changed");
    valid &= require(model.apply(progress(
        41,
        ReceiverPresentationProgressPhase::fatal,
        ReceiverPresentationBottleneck::fatal,
        4)).accepted, "fatal media progress rejected");
    valid &= require(
        model.snapshot().phase == ReceiverPhase::failed
            && model.snapshot().mediaFatalReason == ReceiverPresentationFatalReason::internal
            && model.snapshot().reason == ReceiverPresentationReason::decoderFatal
            && !model.snapshot().shows_video(),
        "fatal media progress did not fail closed"
    );
    return valid;
}

bool copy_layout_window_semantics() {
    ReceiverPresentationSnapshot snapshot;
    snapshot.phase = ReceiverPhase::streaming;
    snapshot.input = ReceiverInputState::local;
    snapshot.detail = ReceiverPresentationDetail::streaming;
    snapshot.projection = ReceiverProjectionMode::mirror;
    snapshot.generation = 1;
    snapshot.anchorDecoded = true;
    snapshot.inputReturnSupported = true;
    const auto copy = receiver_presentation_copy(snapshot);
    bool valid = require(
        std::wstring_view(copy.detail).find(L"mirrors") != std::wstring_view::npos
            && !snapshot.right_alt_hint_visible()
            && std::wstring_view(copy.footer).find(L"Right Alt") == std::wstring_view::npos,
        "view-only/local presentation must not claim Right Alt exits remote control"
    );
    snapshot.input = ReceiverInputState::remote;
    valid &= require(snapshot.right_alt_hint_visible()
        && std::wstring_view(receiver_presentation_copy(snapshot).footer).find(L"Right Alt")
            != std::wstring_view::npos, "actual remote ownership retains escape hint");
    snapshot.input = ReceiverInputState::local;
    const auto layout = receiver_window_layout(1280, 800, 96, true);
    valid &= require(
        layout.card.x >= 0 && layout.card.y >= 0
            && layout.card.x + layout.card.width <= layout.content.width
            && layout.inspector.x + layout.inspector.width <= layout.content.width
            && (layout.card.x + layout.card.width <= layout.inspector.x
                || layout.card.y + layout.card.height <= layout.inspector.y)
            && layout.action.contains(layout.action.x + 1, layout.action.y + 1),
        "responsive layout escaped or overlapped the client area"
    );
    const auto hidpi = receiver_window_layout(1920, 1300, 192, true);
    const auto compact = receiver_window_layout(
        receiver_minimum_width(96), receiver_minimum_height(96), 96, true);
    valid &= require(receiver_minimum_width(192) == 1520
                         && receiver_minimum_height(192) == 1040
                         && hidpi.action.height > layout.action.height
                         && compact.card.y + compact.card.height <= compact.inspector.y
                         && compact.inspector.y + compact.inspector.height <= compact.footer.y
                         && compact.detail.y + compact.detail.height <= compact.action.y,
                     "DPI or compact layout contract changed");
    ReceiverWindowModel window;
    valid &= require(window.press_f11(ReceiverInputState::remote) == ReceiverWindowCommand::none
                         && window.press_f11(ReceiverInputState::local)
                            == ReceiverWindowCommand::enterFullscreen
                         && window.press_f11(ReceiverInputState::local)
                            == ReceiverWindowCommand::leaveFullscreen
                         && window.request_close() == ReceiverWindowCommand::closeWindow
                         && window.request_close() == ReceiverWindowCommand::none,
                     "single-window keyboard or close contract changed");
    return valid;
}

bool native_input_survives_media_progress_for_fullscreen() {
    RustReceiverPresentation presentation(true);
    ReceiverWindowModel window;
    InputOwnershipState nativeState = InputOwnershipState::local;
    bool valid = require(presentation.available(), "presentation owner available");
    const auto apply = [&](ReceiverPresentationEvent event) {
        const auto result = presentation.apply(event);
        valid &= require(result.accepted, "fullscreen scenario event accepted");
        if (result.accepted && windows_should_reproject_native_input(event.fact)) {
            valid &= require(presentation.apply({
                windows_input_presentation_fact(nativeState), event.generation
            }).accepted, "actual native input projection accepted");
        }
    };
    apply(fact(ReceiverPresentationFact::listenerListening));
    apply(fact(ReceiverPresentationFact::admissionAccepted, 91));
    apply(fact(ReceiverPresentationFact::mediaConfigured, 91, 1920, 1080));
    apply(progress(91, ReceiverPresentationProgressPhase::awaitingAnchor,
                   ReceiverPresentationBottleneck::awaitingAnchor, 1));
    apply(progress(91, ReceiverPresentationProgressPhase::active,
                   ReceiverPresentationBottleneck::none, 2));
    valid &= require(presentation.snapshot().phase == ReceiverPhase::streaming
        && presentation.snapshot().input == ReceiverInputState::local
        && window.press_f11(presentation.snapshot().input) == ReceiverWindowCommand::enterFullscreen,
        "Streaming with actual local input must enter fullscreen after AwaitingAnchor/Active");
    valid &= require(window.press_escape() == ReceiverWindowCommand::leaveFullscreen,
                     "Escape leaves fullscreen after media progress");
    std::uint64_t revision = 3;
    for (const auto state : {InputOwnershipState::arming, InputOwnershipState::remote,
                             InputOwnershipState::releasing}) {
        nativeState = state;
        apply(progress(91, ReceiverPresentationProgressPhase::active,
                       ReceiverPresentationBottleneck::none, revision++));
        valid &= require(window.press_f11(presentation.snapshot().input) == ReceiverWindowCommand::none,
                         "actual non-local native ownership still blocks F11");
    }
    const auto before = presentation.snapshot().input;
    const auto stale = progress(90, ReceiverPresentationProgressPhase::active,
                               ReceiverPresentationBottleneck::none, revision);
    const auto rejected = presentation.apply(stale);
    valid &= require(!rejected.accepted && presentation.snapshot().input == before,
                     "stale media progress cannot change input ownership");
    return valid;
}

bool fail_closed_contract() {
    RustReceiverPresentation withoutInput(false);
    bool valid = require(withoutInput.available(), "input-disabled owner unavailable");
    valid &= require(withoutInput.apply(
        fact(ReceiverPresentationFact::listenerListening)).accepted,
        "listener event rejected");
    valid &= require(withoutInput.apply(
        fact(ReceiverPresentationFact::admissionAccepted, 7)).accepted,
        "admission event rejected");
    valid &= require(withoutInput.apply(
        fact(ReceiverPresentationFact::mediaConfigured, 7, 1280, 720)).accepted,
        "view-only video configuration rejected");
    valid &= require(withoutInput.apply(progress(7, ReceiverPresentationProgressPhase::active,
        ReceiverPresentationBottleneck::none, 1)).accepted,
        "view-only video presentation rejected");
    const auto viewOnly = withoutInput.snapshot();
    ReceiverWindowModel window;
    valid &= require(!viewOnly.inputReturnSupported && viewOnly.shows_video()
                         && viewOnly.input == ReceiverInputState::unavailable
                         && window.press_f11(viewOnly.input, viewOnly.inputReturnSupported)
                            == ReceiverWindowCommand::enterFullscreen
                         && window.press_escape() == ReceiverWindowCommand::leaveFullscreen,
                     "a view-only display must support local fullscreen without enabling input");
    valid &= require(window.press_f11(ReceiverInputState::unavailable, true)
                         == ReceiverWindowCommand::none
                         && window.press_f11(ReceiverInputState::remote, false)
                            == ReceiverWindowCommand::none,
                     "uncertain or inconsistent input ownership must remain blocked");
    const auto rejected = withoutInput.apply(fact(ReceiverPresentationFact::inputRemote, 7));
    valid &= require(!rejected.accepted
                         && rejected.rejection == SC_RECEIVER_PRESENTATION_REJECT_UNSUPPORTED_INPUT
                         && withoutInput.snapshot().input == ReceiverInputState::unavailable,
                     "unsupported input did not reject without mutation");
    valid &= require(sc_windows_receiver_presentation_active_marker_v1() == 1,
                     "active marker missing");
    withoutInput.close();
    valid &= require(!withoutInput.available(), "closed owner remained available");
    return valid;
}

}  // namespace

int main() {
    bool valid = shared_vectors() && extended_active_semantics();
    valid &= copy_layout_window_semantics();
    valid &= fail_closed_contract();
    valid &= native_input_survives_media_progress_for_fullscreen();
    return valid ? EXIT_SUCCESS : EXIT_FAILURE;
}
