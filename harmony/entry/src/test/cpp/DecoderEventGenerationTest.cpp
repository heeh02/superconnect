#include "decoder_event_generation.h"

#include <cassert>
#include <cstdint>
#include <limits>

int main() {
    superconnect::DecoderEventGeneration state;
    assert(!state.enabled());
    assert(!state.accepts(1));

    const uint64_t first = state.activate();
    assert(first != 0);
    assert(state.enabled());
    assert(state.accepts(first));

    state.deactivate();
    assert(!state.enabled());
    assert(!state.accepts(first));

    const uint64_t second = state.activate();
    assert(second != 0 && second != first);
    assert(!state.accepts(first));
    assert(state.accepts(second));

    state.setForTest(std::numeric_limits<uint64_t>::max());
    const uint64_t wrapped = state.activate();
    assert(wrapped == 1); // generation zero is always invalid
    assert(state.accepts(wrapped));
    return 0;
}
