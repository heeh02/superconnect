#pragma once

#include <cstdint>
#include <optional>
#include <span>

namespace superconnect {

/// Borrowed view of one complete FrameCodec VIDEO payload after optional SM
/// metadata validation. sourceFrameId == 0 identifies a legacy payload that
/// cannot participate in cross-stage receiver telemetry.
struct ReceivedVideoAccessUnitView {
    std::span<const std::uint8_t> payload;
    bool keyframe = false;
    bool metadataPresent = false;
    std::uint64_t sourceFrameId = 0;
    std::uint64_t streamEpoch = 0;
};

/// Returns nullopt for empty media or malformed SM metadata. Once the SM magic
/// is present, the payload never falls back to legacy Annex-B interpretation.
[[nodiscard]] std::optional<ReceivedVideoAccessUnitView> decode_received_video_access_unit(
    std::span<const std::uint8_t> payload,
    std::uint8_t frameFlags
) noexcept;

}  // namespace superconnect
