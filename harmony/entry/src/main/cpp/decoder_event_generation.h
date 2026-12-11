#ifndef SUPERCONNECT_DECODER_EVENT_GENERATION_H
#define SUPERCONNECT_DECODER_EVENT_GENERATION_H

#include <cstdint>
#include <limits>

namespace superconnect {

// Pure lifecycle token for decoder -> ArkTS events. The platform bridge owns the lock; this type
// only defines the generation semantics so a queued callback from an old codec/session cannot act
// on a newly registered JS callback.
class DecoderEventGeneration {
public:
    uint64_t activate() {
        generation_ = generation_ == std::numeric_limits<uint64_t>::max() ? 1 : generation_ + 1;
        if (generation_ == 0) generation_ = 1;
        enabled_ = true;
        return generation_;
    }

    void deactivate() { enabled_ = false; }
    bool enabled() const { return enabled_; }
    uint64_t current() const { return generation_; }
    bool accepts(uint64_t generation) const {
        return enabled_ && generation != 0 && generation == generation_;
    }

#if defined(SUPERCONNECT_TESTING)
    void setForTest(uint64_t generation) {
        generation_ = generation;
        enabled_ = false;
    }
#endif

private:
    uint64_t generation_ = 0;
    bool enabled_ = false;
};

} // namespace superconnect

#endif // SUPERCONNECT_DECODER_EVENT_GENERATION_H
