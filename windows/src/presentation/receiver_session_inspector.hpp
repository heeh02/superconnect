#pragma once

#include "presentation/receiver_presentation.hpp"
#include "superconnect_receiver_progress.h"

#include <chrono>
#include <cstdint>
#include <optional>

namespace superconnect {

/// Existing core evidence paired with the product session that owns the decoder generation.
/// The wrapper adds no lifecycle state and owns no platform resource.
struct ReceiverSessionInspectorEvidence {
    std::uint64_t sessionGeneration = 0;
    ScReceiverProgressSnapshotV1 progress{};
};

/// Read-only UI projection. Presented is deliberately unavailable until Windows supplies a
/// trustworthy scan-out callback for the same sourceFrameId.
struct ReceiverSessionInspectorSnapshot {
    ReceiverPhase phase = ReceiverPhase::listening;
    ReceiverPresentationDetail detail = ReceiverPresentationDetail::startingListener;
    ReceiverPresentationBottleneck bottleneck = ReceiverPresentationBottleneck::awaitingAnchor;
    std::uint64_t decoderGeneration = 0;
    std::uint64_t receiverComplete = 0;
    std::uint64_t decoderSubmitted = 0;
    std::uint64_t decoderOutput = 0;
    std::uint64_t renderCalled = 0;
    std::uint64_t presented = 0;
    bool evidenceAvailable = false;
};

struct ReceiverSessionInspectorCopy {
    const wchar_t* title = L"协同状态";
    const wchar_t* phase = L"等待设备";
    const wchar_t* automaticAction = L"自动启动监听";
    const wchar_t* bottleneck = L"等待接收端证据";
    const wchar_t* evidence = L"等待接收端证据";
    const wchar_t* presented = L"未提供 / 0";
};

[[nodiscard]] ReceiverSessionInspectorSnapshot receiver_session_inspector_snapshot(
    const ReceiverPresentationSnapshot& presentation,
    const std::optional<ReceiverSessionInspectorEvidence>& evidence
) noexcept;

[[nodiscard]] ReceiverSessionInspectorCopy receiver_session_inspector_copy(
    const ReceiverSessionInspectorSnapshot& snapshot
) noexcept;

/// UI-only pacing gate. Runtime callers pass std::chrono::steady_clock::now(), preventing wall
/// clock changes from causing repaint bursts. It has no effect on media/network scheduling.
class ReceiverSessionInspectorCadence final {
public:
    using Clock = std::chrono::steady_clock;
    using TimePoint = Clock::time_point;

    [[nodiscard]] bool ready(TimePoint now) const noexcept;
    [[nodiscard]] std::uint32_t remaining_milliseconds(TimePoint now) const noexcept;
    void did_publish(TimePoint now) noexcept;
    void reset() noexcept;

    static constexpr std::chrono::milliseconds minimumInterval{250};

private:
    TimePoint lastPublished_{};
    bool hasPublished_ = false;
};

}  // namespace superconnect
