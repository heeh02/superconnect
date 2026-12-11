#pragma once

#include <cstddef>
#include <cstdint>
#include <span>
#include <stdexcept>
#include <vector>

namespace superconnect {

inline constexpr std::size_t kFrameHeaderSize = 6;
inline constexpr std::uint32_t kMaxFramePayload = 16U * 1024U * 1024U;

enum class Channel : std::uint8_t {
    control = 0,
    video = 1,
    input = 2,
    audio = 3,
    stats = 4,
};

struct Frame {
    std::uint8_t channel = 0;
    std::uint8_t flags = 0;
    std::vector<std::uint8_t> payload;

    bool operator==(const Frame&) const = default;
};

std::vector<std::uint8_t> encode_frame(
    std::uint8_t channel,
    std::uint8_t flags,
    std::span<const std::uint8_t> payload
);

inline std::vector<std::uint8_t> encode_frame(
    Channel channel,
    std::uint8_t flags,
    std::span<const std::uint8_t> payload
) {
    return encode_frame(static_cast<std::uint8_t>(channel), flags, payload);
}

class FrameDecoder {
public:
    FrameDecoder();
    ~FrameDecoder();
    FrameDecoder(const FrameDecoder&) = delete;
    FrameDecoder& operator=(const FrameDecoder&) = delete;

    std::vector<Frame> push(std::span<const std::uint8_t> bytes);

private:
    void* decoder_ = nullptr;
};

}  // namespace superconnect
