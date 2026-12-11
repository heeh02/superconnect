#ifndef SUPERCONNECT_DECODER_PROGRESS_H
#define SUPERCONNECT_DECODER_PROGRESS_H

#include <cstdint>
#include <limits>

namespace superconnect {

/// Decoder-boundary evidence for one native codec generation.
///
/// This value object owns no codec, surface, callback or lock. VideoDecoder calls it while holding
/// its existing owner mutex. Generation checks make late callbacks from a detached codec harmless.
struct DecoderProgressSnapshot {
    std::uint64_t generation = 0;
    std::uint64_t decoderSubmitted = 0;
    std::uint64_t decoderOutput = 0;
    std::uint64_t renderCalled = 0;
    std::uint32_t lastDecoderSubmittedFrameId = 0;
    std::uint32_t lastDecoderOutputFrameId = 0;
    std::uint32_t lastRenderCalledFrameId = 0;
};

class DecoderProgress {
public:
    bool beginGeneration(std::uint64_t generation) {
        if (generation == 0) return false;
        state_ = {};
        state_.generation = generation;
        return true;
    }

    void endGeneration(std::uint64_t generation) {
        if (generation == 0 || generation != state_.generation) return;
        state_ = {};
    }

    bool recordDecoderSubmitted(std::uint64_t generation, std::uint32_t sourceFrameId) {
        if (!accepts(generation)) return false;
        increment(state_.decoderSubmitted);
        state_.lastDecoderSubmittedFrameId = sourceFrameId;
        return true;
    }

    bool recordDecoderOutput(std::uint64_t generation, std::uint32_t sourceFrameId) {
        if (!accepts(generation)) return false;
        increment(state_.decoderOutput);
        state_.lastDecoderOutputFrameId = sourceFrameId;
        return true;
    }

    bool recordRenderCalled(std::uint64_t generation, std::uint32_t sourceFrameId) {
        if (!accepts(generation)) return false;
        increment(state_.renderCalled);
        state_.lastRenderCalledFrameId = sourceFrameId;
        return true;
    }

    DecoderProgressSnapshot snapshot() const { return state_; }

private:
    bool accepts(std::uint64_t generation) const {
        return generation != 0 && generation == state_.generation;
    }

    static void increment(std::uint64_t& value) {
        if (value != std::numeric_limits<std::uint64_t>::max()) ++value;
    }

    DecoderProgressSnapshot state_{};
};

}  // namespace superconnect

#endif  // SUPERCONNECT_DECODER_PROGRESS_H
