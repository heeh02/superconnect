#pragma once

#include "superconnect_core.h"

#include <array>
#include <cstddef>
#include <cstdint>
#include <vector>

#if defined(__GNUC__) || defined(__clang__)
#define SC_HARMONY_WIRE_EXPORT __attribute__((visibility("default")))
#else
#define SC_HARMONY_WIRE_EXPORT
#endif

extern "C" SC_HARMONY_WIRE_EXPORT uint32_t sc_harmony_wire_active_marker_v1(void);

namespace superconnect::wire {

constexpr size_t kFrameHeaderSize = 6;
constexpr size_t kMaxFramePayload = 16U * 1024U * 1024U;

struct DecodedFrame {
    uint8_t channel = 0;
    uint8_t flags = 0;
    std::vector<uint8_t> payload;
};

struct InputFields {
    uint8_t type = 0;
    uint8_t tool = 0;
    uint8_t buttons = 0;
    uint8_t flags = 0;
    uint64_t timestamp_ms = 0;
    float x = 0;
    float y = 0;
    float pressure = 0;
    float tilt_x = 0;
    float tilt_y = 0;
    float scroll_x = 0;
    float scroll_y = 0;
    uint16_t key_code = 0;
    uint16_t pointer_id = 0;
};

struct VideoMetaDecode {
    uint32_t result = 0;
    uint32_t wire_version = 0;
    bool is_synthetic = false;
    bool is_keyframe = false;
    uint32_t source_frame_id = 0;
    uint32_t capture_time_ms = 0;
    uint32_t access_unit_seq = 0;
    uint32_t payload_offset = 0;
    uint64_t stream_epoch = 0;
};

ScStatus EncodeFrame(uint8_t channel, uint8_t flags, const uint8_t* payload,
                     size_t payload_length, std::vector<uint8_t>* output);
ScStatus EncodeInput(const InputFields& input, std::array<uint8_t, 44>* output);
ScStatus EncodeVideoMeta(uint32_t wire_version, bool is_synthetic, bool is_keyframe,
                         uint32_t source_frame_id, uint32_t capture_time_ms,
                         uint32_t access_unit_seq, uint64_t stream_epoch,
                         std::vector<uint8_t>* output);
ScStatus ParseVideoMeta(const uint8_t* bytes, size_t length, VideoMetaDecode* output);
bool IsValidTypedArrayRange(size_t buffer_length, size_t byte_offset,
                            size_t element_length, size_t element_size);

class FrameDecoder final {
public:
    FrameDecoder();
    ~FrameDecoder();

    FrameDecoder(const FrameDecoder&) = delete;
    FrameDecoder& operator=(const FrameDecoder&) = delete;
    FrameDecoder(FrameDecoder&&) = delete;
    FrameDecoder& operator=(FrameDecoder&&) = delete;

    bool IsOpen() const { return decoder_ != nullptr; }
    ScStatus Push(const uint8_t* bytes, size_t length, std::vector<DecodedFrame>* output);
    ScStatus Reset();
    void Close();

private:
    ScStatus PushSlice(const uint8_t* bytes, size_t length);
    ScStatus Drain(std::vector<DecodedFrame>* output);

    ScFrameDecoderV1* decoder_ = nullptr;
    std::array<uint8_t, kFrameHeaderSize> header_ = {};
    size_t header_length_ = 0;
    size_t payload_remaining_ = 0;
};

} // namespace superconnect::wire

#undef SC_HARMONY_WIRE_EXPORT
