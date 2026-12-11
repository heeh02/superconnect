#pragma once

#include "presentation/receiver_presentation.hpp"
#include "superconnect_receiver_presentation.h"

#include <cstdint>

#if defined(_WIN32)
#define SC_WINDOWS_RECEIVER_PRESENTATION_EXPORT __declspec(dllexport)
#else
#define SC_WINDOWS_RECEIVER_PRESENTATION_EXPORT
#endif

extern "C" SC_WINDOWS_RECEIVER_PRESENTATION_EXPORT std::uint32_t
sc_windows_receiver_presentation_active_marker_v1(void);

namespace superconnect {

struct ReceiverPresentationApplyResult {
    bool accepted = false;
    bool changed = false;
    std::uint32_t rejection = SC_RECEIVER_PRESENTATION_REJECT_NONE;
};

/// UI-thread, single-owner RAII boundary over the effect-free Rust presentation reducer.
/// It retains no platform callback and owns no listener, decoder, renderer, input or UI effect.
class RustReceiverPresentation final {
public:
    explicit RustReceiverPresentation(bool inputReturnSupported) noexcept;
    RustReceiverPresentation(
        bool inputReturnSupported,
        ReceiverInputState initialInput
    ) noexcept;
    ~RustReceiverPresentation();

    RustReceiverPresentation(const RustReceiverPresentation&) = delete;
    RustReceiverPresentation& operator=(const RustReceiverPresentation&) = delete;
    RustReceiverPresentation(RustReceiverPresentation&&) = delete;
    RustReceiverPresentation& operator=(RustReceiverPresentation&&) = delete;

    [[nodiscard]] bool available() const noexcept;
    [[nodiscard]] ReceiverPresentationApplyResult apply(
        const ReceiverPresentationEvent& event
    ) noexcept;
    [[nodiscard]] const ReceiverPresentationSnapshot& snapshot() const noexcept {
        return snapshot_;
    }
    void close() noexcept;

private:
    [[nodiscard]] bool refresh() noexcept;
    [[nodiscard]] bool decode(
        const ScReceiverPresentationSnapshotV1& raw
    ) noexcept;
    void fail_closed() noexcept;

    ScReceiverPresentationV1* handle_ = nullptr;
    ReceiverPresentationSnapshot snapshot_{};
    bool failedClosed_ = false;
};

}  // namespace superconnect
