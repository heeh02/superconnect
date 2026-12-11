#pragma once

#include "superconnect_receiver_progress.h"

#include <cstdint>

#if defined(_WIN32)
#define SC_WINDOWS_RECEIVER_PROGRESS_EXPORT __declspec(dllexport)
#else
#define SC_WINDOWS_RECEIVER_PROGRESS_EXPORT
#endif

extern "C" SC_WINDOWS_RECEIVER_PROGRESS_EXPORT std::uint32_t
sc_windows_receiver_progress_active_marker_v1(void);

namespace superconnect {

struct RustReceiverProgressEvent {
    std::uint32_t type = 0;
    bool anchor = false;
    std::uint32_t fatalReason = 0;
    std::uint64_t generation = 0;
    std::uint64_t sourceFrameId = 0;
    std::uint64_t observedAtUs = 0;
};

/// Typed, single-owner RAII adapter over ScReceiverProgress. It owns no clock,
/// socket, decoder, renderer or UI and must be called serially by one driver.
class RustReceiverProgress final {
public:
    RustReceiverProgress(
        std::uint32_t maxTrackedFrames,
        std::uint64_t generation,
        std::uint64_t startedAtUs
    ) noexcept;
    ~RustReceiverProgress();

    RustReceiverProgress(const RustReceiverProgress&) = delete;
    RustReceiverProgress& operator=(const RustReceiverProgress&) = delete;

    [[nodiscard]] bool available() const noexcept;
    [[nodiscard]] ScStatus apply(
        const RustReceiverProgressEvent& event,
        ScReceiverProgressEffectV1& output
    ) noexcept;
    [[nodiscard]] ScStatus snapshot(
        std::uint64_t observedAtUs,
        ScReceiverProgressSnapshotV1& output
    ) const noexcept;
    void close() noexcept;

private:
    ScReceiverProgressV1* handle_ = nullptr;
};

}  // namespace superconnect
