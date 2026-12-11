#include "AndroidWireBridge.h"

#include <array>
#include <cstdint>
#include <vector>

using superconnect::android_wire::DecodedFrame;
using superconnect::android_wire::FrameDecoder;
using superconnect::android_wire::InputFields;
using superconnect::android_wire::VideoMetaFields;

namespace {

bool frame_parity() {
    const std::array<std::uint8_t, 2> payload{0x68, 0x69};
    std::vector<std::uint8_t> encoded;
    if (superconnect::android_wire::EncodeFrame(2, 1, payload.data(), payload.size(), &encoded) != SC_OK) {
        return false;
    }
    const std::vector<std::uint8_t> expected{2, 1, 2, 0, 0, 0, 0x68, 0x69};
    if (encoded != expected) return false;

    FrameDecoder decoder;
    std::vector<DecodedFrame> frames;
    for (const auto byte : encoded) {
        if (decoder.Push(&byte, 1, &frames) != SC_OK) return false;
    }
    return frames.size() == 1 && frames[0].channel == 2 && frames[0].flags == 1 &&
        frames[0].payload == std::vector<std::uint8_t>({0x68, 0x69});
}

bool poison_and_reset() {
    FrameDecoder decoder;
    std::vector<DecodedFrame> frames;
    const std::array<std::uint8_t, 6> oversize{0, 0, 1, 0, 0, 1};
    if (decoder.Push(oversize.data(), oversize.size(), &frames) != SC_FRAME_TOO_LARGE) return false;
    const std::uint8_t byte = 0;
    if (decoder.Push(&byte, 1, &frames) != SC_DECODER_POISONED) return false;
    if (decoder.Reset() != SC_OK) return false;
    const std::array<std::uint8_t, 6> empty{0, 0, 0, 0, 0, 0};
    return decoder.Push(empty.data(), empty.size(), &frames) == SC_OK && frames.size() == 1;
}

bool input_parity() {
    InputFields input{};
    input.type = 7;
    input.tool = 3;
    input.timestamp_ms = 0x0102030405060708ULL;
    input.x = 1.0F;
    std::array<std::uint8_t, 44> bytes{};
    if (superconnect::android_wire::EncodeInput(input, &bytes) != SC_OK) return false;
    InputFields decoded{};
    return superconnect::android_wire::DecodeInput(bytes.data(), bytes.size(), &decoded) == SC_OK &&
        decoded.type == input.type && decoded.tool == input.tool &&
        decoded.timestamp_ms == input.timestamp_ms && decoded.x == input.x;
}

bool video_meta_parity() {
    VideoMetaFields input{};
    input.wire_version = 2;
    input.is_keyframe = true;
    input.source_frame_id = 9;
    input.capture_time_ms = 10;
    input.access_unit_seq = 11;
    input.stream_epoch = 0x0102030405060708ULL;
    std::vector<std::uint8_t> bytes;
    if (superconnect::android_wire::EncodeVideoMeta(input, &bytes) != SC_OK || bytes.size() != 24) return false;
    superconnect::android_wire::VideoMetaDecode decoded{};
    return superconnect::android_wire::DecodeVideoMeta(bytes.data(), bytes.size(), &decoded) == SC_OK &&
        decoded.result == SC_VIDEO_META_VALID && decoded.wire_version == 2 &&
        decoded.is_keyframe && decoded.stream_epoch == input.stream_epoch;
}

bool scoped_transient_wipes() {
    std::array<std::uint8_t, 32> record{};
    record.fill(0x5a);
    {
        superconnect::android_wire::ScopedObjectWipe<decltype(record)> guard(&record);
    }
    for (const auto byte : record) if (byte != 0) return false;

    std::vector<std::uint8_t> bytes(257, 0x6b);
    {
        superconnect::android_wire::ScopedVectorWipe<std::uint8_t> guard(&bytes);
    }
    for (const auto byte : bytes) if (byte != 0) return false;
    return true;
}

}  // namespace

int main() {
    if (sc_android_wire_active_marker_v1() != SC_API_VERSION_V1) return 1;
    if (!frame_parity()) return 2;
    if (!poison_and_reset()) return 3;
    if (!input_parity()) return 4;
    if (!video_meta_parity()) return 5;
    if (!scoped_transient_wipes()) return 6;
    return 0;
}
