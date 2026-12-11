#pragma once

#ifdef _WIN32

#include <cstdint>
#include <optional>
#include <span>
#include <vector>

namespace superconnect::h264 {

/// Normalizes the formats exposed by the Microsoft H.264 MFT. Sequence headers may be Annex-B
/// or an AVCDecoderConfigurationRecord; encoded payloads may be Annex-B or four-byte NALU length
/// prefixed. Other representations are rejected instead of being guessed.
std::optional<std::vector<std::uint8_t>> to_annex_b(
    std::span<const std::uint8_t> bytes,
    bool sequenceHeader
);

bool contains_nal_type(std::span<const std::uint8_t> annexB, std::uint8_t type);

bool has_parameter_sets_before_idr(std::span<const std::uint8_t> annexB);

}  // namespace superconnect::h264

#endif
