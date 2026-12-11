#ifndef SUPERCONNECT_DECODER_FATAL_LIFECYCLE_H
#define SUPERCONNECT_DECODER_FATAL_LIFECYCLE_H

#include <cstdint>
#include <limits>

namespace superconnect {

// Pure codec-generation state. Platform callbacks only reduce facts here; stop/destroy remains an
// explicit driver effect executed later on the ArkTS/NAPI control thread.
enum class DecoderFatalPhase : std::uint8_t {
    Inactive = 0,
    AwaitingAnchor = 1,
    Active = 2,
    Fatal = 3,
};

class DecoderFatalLifecycle {
public:
    std::uint64_t decoderStarted() {
        generation_ = generation_ == std::numeric_limits<std::uint64_t>::max()
            ? 1
            : generation_ + 1;
        if (generation_ == 0) generation_ = 1;
        phase_ = DecoderFatalPhase::AwaitingAnchor;
        return generation_;
    }

    void decoderStartFailed(std::uint64_t generation) {
        if (isCurrent(generation)) phase_ = DecoderFatalPhase::Inactive;
    }

    void stopped() { phase_ = DecoderFatalPhase::Inactive; }

    bool fatalObserved(std::uint64_t generation) {
        if (!isCurrent(generation)) return false;
        if (phase_ != DecoderFatalPhase::AwaitingAnchor
            && phase_ != DecoderFatalPhase::Active) {
            return false;
        }
        phase_ = DecoderFatalPhase::Fatal;
        return true;
    }

    // Called only from the control-thread rebuild seam. Returning false makes stale/duplicate fatal
    // events fail closed before the platform driver can detach a newer codec.
    bool beginRebuild(std::uint64_t generation) {
        if (generation == 0 || generation != generation_ || phase_ != DecoderFatalPhase::Fatal) {
            return false;
        }
        phase_ = DecoderFatalPhase::Inactive;
        return true;
    }

    bool anchorAccepted(std::uint64_t generation) {
        if (generation == 0 || generation != generation_
            || phase_ != DecoderFatalPhase::AwaitingAnchor) {
            return false;
        }
        phase_ = DecoderFatalPhase::Active;
        return true;
    }

    void dependencyLost(std::uint64_t generation) {
        if (generation != 0 && generation == generation_
            && (phase_ == DecoderFatalPhase::Active
                || phase_ == DecoderFatalPhase::AwaitingAnchor)) {
            phase_ = DecoderFatalPhase::AwaitingAnchor;
        }
    }

    bool acceptsSubmissions() const {
        return phase_ == DecoderFatalPhase::AwaitingAnchor
            || phase_ == DecoderFatalPhase::Active;
    }

    bool requiresAnchor() const {
        return phase_ == DecoderFatalPhase::AwaitingAnchor
            || phase_ == DecoderFatalPhase::Fatal;
    }
    bool isCurrent(std::uint64_t generation) const {
        return generation != 0 && generation == generation_
            && phase_ != DecoderFatalPhase::Inactive;
    }
    std::uint64_t generation() const { return generation_; }
    DecoderFatalPhase phase() const { return phase_; }

private:
    std::uint64_t generation_ = 0;
    DecoderFatalPhase phase_ = DecoderFatalPhase::Inactive;
};

}  // namespace superconnect

#endif  // SUPERCONNECT_DECODER_FATAL_LIFECYCLE_H
