#include "decoder_progress.h"

#include <cassert>
#include <cstdint>

int main() {
    superconnect::DecoderProgress progress;
    auto empty = progress.snapshot();
    assert(empty.generation == 0);
    assert(empty.decoderSubmitted == 0);
    assert(empty.decoderOutput == 0);
    assert(empty.renderCalled == 0);

    assert(progress.beginGeneration(7));
    assert(progress.recordDecoderSubmitted(7, 101));
    assert(progress.recordDecoderSubmitted(7, 102));
    assert(progress.recordDecoderOutput(7, 101));
    assert(progress.recordRenderCalled(7, 101));

    auto live = progress.snapshot();
    assert(live.generation == 7);
    assert(live.decoderSubmitted == 2);
    assert(live.decoderOutput == 1);
    assert(live.renderCalled == 1);
    assert(live.lastDecoderSubmittedFrameId == 102);
    assert(live.lastDecoderOutputFrameId == 101);
    assert(live.lastRenderCalledFrameId == 101);

    // Late callbacks from a detached codec generation must not pollute the replacement's evidence.
    assert(progress.beginGeneration(8));
    assert(!progress.recordDecoderOutput(7, 999));
    assert(!progress.recordRenderCalled(7, 999));
    auto replacement = progress.snapshot();
    assert(replacement.generation == 8);
    assert(replacement.decoderSubmitted == 0);
    assert(replacement.decoderOutput == 0);
    assert(replacement.renderCalled == 0);

    assert(!progress.beginGeneration(0));
    assert(progress.snapshot().generation == 8);
    progress.endGeneration(7);  // stale end is a no-op
    assert(progress.snapshot().generation == 8);
    progress.endGeneration(8);
    assert(progress.snapshot().generation == 0);
    return 0;
}
