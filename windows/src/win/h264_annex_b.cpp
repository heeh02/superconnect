#include "win/h264_annex_b.hpp"

#ifdef _WIN32

#include <cstddef>

namespace superconnect::h264 {
namespace {

bool has_start_code(std::span<const std::uint8_t> bytes, std::size_t offset) {
    return offset + 3 <= bytes.size() && bytes[offset] == 0 && bytes[offset + 1] == 0
        && (bytes[offset + 2] == 1
            || (offset + 4 <= bytes.size() && bytes[offset + 2] == 0
                && bytes[offset + 3] == 1));
}

void append_nal(
    std::span<const std::uint8_t> bytes,
    std::size_t offset,
    std::size_t length,
    std::vector<std::uint8_t>& output
) {
    output.insert(output.end(), {0, 0, 0, 1});
    output.insert(
        output.end(),
        bytes.begin() + static_cast<std::ptrdiff_t>(offset),
        bytes.begin() + static_cast<std::ptrdiff_t>(offset + length)
    );
}

bool append_length_prefixed(
    std::span<const std::uint8_t> bytes,
    std::vector<std::uint8_t>& output
) {
    std::size_t offset = 0;
    while (offset < bytes.size()) {
        if (offset + 4 > bytes.size()) return false;
        const std::uint32_t length =
            (static_cast<std::uint32_t>(bytes[offset]) << 24U)
            | (static_cast<std::uint32_t>(bytes[offset + 1]) << 16U)
            | (static_cast<std::uint32_t>(bytes[offset + 2]) << 8U)
            | bytes[offset + 3];
        offset += 4;
        if (length == 0 || length > bytes.size() - offset) return false;
        append_nal(bytes, offset, length, output);
        offset += length;
    }
    return !output.empty();
}

bool append_avcc(
    std::span<const std::uint8_t> bytes,
    std::vector<std::uint8_t>& output
) {
    if (bytes.size() < 7 || bytes[0] != 1) return false;
    std::size_t offset = 5;
    const std::size_t spsCount = bytes[offset++] & 0x1FU;
    for (std::size_t index = 0; index < spsCount; ++index) {
        if (offset + 2 > bytes.size()) return false;
        const std::size_t length =
            (static_cast<std::size_t>(bytes[offset]) << 8U) | bytes[offset + 1];
        offset += 2;
        if (length == 0 || length > bytes.size() - offset) return false;
        append_nal(bytes, offset, length, output);
        offset += length;
    }
    if (offset >= bytes.size()) return false;
    const std::size_t ppsCount = bytes[offset++];
    for (std::size_t index = 0; index < ppsCount; ++index) {
        if (offset + 2 > bytes.size()) return false;
        const std::size_t length =
            (static_cast<std::size_t>(bytes[offset]) << 8U) | bytes[offset + 1];
        offset += 2;
        if (length == 0 || length > bytes.size() - offset) return false;
        append_nal(bytes, offset, length, output);
        offset += length;
    }
    return !output.empty();
}

}  // namespace

std::optional<std::vector<std::uint8_t>> to_annex_b(
    std::span<const std::uint8_t> bytes,
    bool sequenceHeader
) {
    if (bytes.empty()) return std::nullopt;
    if (has_start_code(bytes, 0)) return std::vector<std::uint8_t>(bytes.begin(), bytes.end());
    std::vector<std::uint8_t> output;
    if (sequenceHeader && append_avcc(bytes, output)) return output;
    output.clear();
    if (append_length_prefixed(bytes, output)) return output;
    return std::nullopt;
}

bool contains_nal_type(std::span<const std::uint8_t> annexB, std::uint8_t type) {
    for (std::size_t offset = 0; offset + 3 <= annexB.size();) {
        if (!has_start_code(annexB, offset)) {
            ++offset;
            continue;
        }
        offset += annexB[offset + 2] == 1 ? 3 : 4;
        if (offset < annexB.size() && (annexB[offset] & 0x1FU) == type) return true;
    }
    return false;
}

bool has_parameter_sets_before_idr(std::span<const std::uint8_t> annexB) {
    bool hasSps = false;
    bool hasPps = false;
    for (std::size_t offset = 0; offset + 3 <= annexB.size();) {
        if (!has_start_code(annexB, offset)) {
            ++offset;
            continue;
        }
        offset += annexB[offset + 2] == 1 ? 3 : 4;
        if (offset >= annexB.size()) break;
        const std::uint8_t type = annexB[offset] & 0x1FU;
        if (type == 7) hasSps = true;
        if (type == 8) hasPps = true;
        if (type == 5) return hasSps && hasPps;
    }
    return false;
}

}  // namespace superconnect::h264

#endif
