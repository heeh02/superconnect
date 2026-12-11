#include "decoder_fatal_lifecycle.h"
#include "video_submission_admission.h"

#include <cstdio>
#include <cstdlib>

namespace {

using superconnect::DecoderFatalLifecycle;
using superconnect::DecoderFatalPhase;
using superconnect::DecidePushAccessUnit;
using superconnect::PushAccessUnitResult;

void Require(bool condition, const char* message) {
    if (!condition) {
        std::fprintf(stderr, "Decoder fatal lifecycle failed: %s\n", message);
        std::exit(1);
    }
}

}  // namespace

int main() {
    DecoderFatalLifecycle state;
    Require(state.phase() == DecoderFatalPhase::Inactive, "starts inactive");
    Require(!state.acceptsSubmissions(), "inactive decoder rejects access units");

    const uint64_t first = state.decoderStarted();
    Require(first != 0, "running decoder has a non-zero generation");
    Require(state.phase() == DecoderFatalPhase::AwaitingAnchor, "new decoder awaits an anchor");

    const auto firstP = DecidePushAccessUnit(
        state.acceptsSubmissions(), state.requiresAnchor(), false, false);
    Require(firstP.result == PushAccessUnitResult::DroppedAwaitingKeyframe,
            "new generation rejects P-frames before its anchor");
    const auto firstAnchor = DecidePushAccessUnit(
        state.acceptsSubmissions(), state.requiresAnchor(), true, false);
    Require(firstAnchor.result == PushAccessUnitResult::Accepted,
            "new generation accepts a reliable anchor");
    Require(state.anchorAccepted(first), "anchor activates the matching generation");
    Require(state.phase() == DecoderFatalPhase::Active, "anchor makes decoder active");

    Require(!state.fatalObserved(first + 1), "foreign generation error is ignored");
    Require(state.fatalObserved(first), "first fatal error is emitted");
    Require(state.phase() == DecoderFatalPhase::Fatal, "fatal state rejects codec reuse");
    Require(!state.acceptsSubmissions(), "fatal decoder rejects P-frames and anchors");
    Require(!state.fatalObserved(first), "duplicate fatal error is coalesced");
    Require(state.beginRebuild(first), "matching fatal generation can rebuild once");
    Require(!state.beginRebuild(first), "same generation cannot rebuild twice");

    // A failed codec creation stays inactive. Late callbacks from the detached generation remain stale.
    const uint64_t failed = state.decoderStarted();
    Require(failed != first, "rebuild attempt gets a fresh generation");
    state.decoderStartFailed(failed);
    Require(state.phase() == DecoderFatalPhase::Inactive, "failed rebuild stays inactive");
    Require(!state.fatalObserved(first), "late old fatal cannot revive a failed rebuild");

    // A later successful config starts yet another generation, which must anchor before any P-frame.
    const uint64_t recovered = state.decoderStarted();
    Require(recovered != first && recovered != failed, "successful rebuild uses a fresh generation");
    Require(!state.fatalObserved(first), "late old error cannot pollute recovered generation");
    const auto recoveredP = DecidePushAccessUnit(
        state.acceptsSubmissions(), state.requiresAnchor(), false, false);
    Require(recoveredP.result == PushAccessUnitResult::DroppedAwaitingKeyframe,
            "recovered generation still rejects P-frame before anchor");
    Require(state.anchorAccepted(recovered), "recovered generation accepts its own anchor");
    Require(state.phase() == DecoderFatalPhase::Active, "recovered anchor restores active state");
    return 0;
}
