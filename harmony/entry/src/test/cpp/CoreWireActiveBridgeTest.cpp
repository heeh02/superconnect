#include "CoreWireActiveBridge.h"

#include <array>
#include <cstdint>
#include <cstdio>
#include <vector>

namespace {

int failures = 0;

void Check(bool condition, const char* name) {
    if (!condition) {
        std::fprintf(stderr, "FAIL: %s\n", name);
        ++failures;
    }
}

void TestFrameCodec() {
    Check(superconnect::wire::IsValidTypedArrayRange(12, 3, 4, 1), "byte offset range");
    Check(!superconnect::wire::IsValidTypedArrayRange(6, 3, 4, 1), "byte view overrun");
    Check(!superconnect::wire::IsValidTypedArrayRange(8, 9, 0, 1), "byte offset beyond buffer");
    Check(!superconnect::wire::IsValidTypedArrayRange(8, 0, 1, 0), "zero element size");
    const std::array<uint8_t, 4> payload = {0xde, 0xad, 0xbe, 0xef};
    std::vector<uint8_t> encoded;
    Check(superconnect::wire::EncodeFrame(1, 1, payload.data(), payload.size(), &encoded) == SC_OK,
          "frame encode status");
    Check(encoded == std::vector<uint8_t>({1, 1, 4, 0, 0, 0, 0xde, 0xad, 0xbe, 0xef}),
          "frame encode bytes");

    superconnect::wire::FrameDecoder decoder;
    std::vector<superconnect::wire::DecodedFrame> decoded;
    for (const uint8_t byte : encoded) {
        Check(decoder.Push(&byte, 1, &decoded) == SC_OK, "fragmented decoder status");
    }
    Check(decoded.size() == 1 && decoded[0].channel == 1 && decoded[0].flags == 1 &&
              decoded[0].payload == std::vector<uint8_t>(payload.begin(), payload.end()),
          "fragmented decoder payload");

    std::vector<uint8_t> coalesced = encoded;
    coalesced.insert(coalesced.end(), encoded.begin(), encoded.end());
    decoded.clear();
    Check(decoder.Push(coalesced.data(), coalesced.size(), &decoded) == SC_OK &&
              decoded.size() == 2,
          "coalesced decoder frames");

    const std::array<uint8_t, 6> oversized = {1, 0, 1, 0, 0, 1};
    decoded.clear();
    Check(decoder.Push(oversized.data(), oversized.size(), &decoded) == SC_FRAME_TOO_LARGE,
          "oversize status");
    Check(decoder.Push(nullptr, 0, &decoded) == SC_DECODER_POISONED, "poison is stable");
    Check(decoder.Reset() == SC_OK, "decoder reset");
    Check(decoder.Push(encoded.data(), encoded.size(), &decoded) == SC_OK && decoded.size() == 1,
          "decoder works after reset");
    decoder.Close();
    Check(decoder.Push(nullptr, 0, &decoded) == SC_INVALID_ARGUMENT, "closed decoder rejects push");
}

void TestInputAndVideoMeta() {
    superconnect::wire::InputFields input = {};
    input.type = 2;
    input.tool = 2;
    input.buttons = 3;
    input.flags = 5;
    input.timestamp_ms = 1234567890123ULL;
    input.x = 0.5F;
    input.y = 0.25F;
    input.pressure = 0.75F;
    input.tilt_x = 10.0F;
    input.tilt_y = -20.0F;
    input.scroll_x = 3.5F;
    input.scroll_y = -7.25F;
    input.key_code = 0x1234;
    input.pointer_id = 0x5678;
    std::array<uint8_t, 44> encoded = {};
    Check(superconnect::wire::EncodeInput(input, &encoded) == SC_OK, "input encode status");
    const std::array<uint8_t, 44> expected = {
        0x02, 0x02, 0x03, 0x05, 0xcb, 0x04, 0xfb, 0x71, 0x1f, 0x01, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x3f, 0x00, 0x00, 0x80, 0x3e, 0x00, 0x00, 0x40, 0x3f,
        0x00, 0x00, 0x20, 0x41, 0x00, 0x00, 0xa0, 0xc1, 0x00, 0x00, 0x60, 0x40,
        0x00, 0x00, 0xe8, 0xc0, 0x34, 0x12, 0x78, 0x56,
    };
    Check(encoded == expected, "input encode bytes");

    const std::array<uint8_t, 21> meta = {
        0x53, 0x4d, 0x01, 0xfc, 0x04, 0x03, 0x02, 0x01, 0x0d, 0x0c, 0x0b,
        0x0a, 0x14, 0x13, 0x12, 0x11, 0x00, 0x00, 0x00, 0x01, 0x67,
    };
    superconnect::wire::VideoMetaDecode parsed = {};
    Check(superconnect::wire::ParseVideoMeta(meta.data(), meta.size(), &parsed) == SC_OK,
          "video meta status");
    Check(parsed.result == SC_VIDEO_META_VALID && parsed.wire_version == 1 &&
              parsed.source_frame_id == 0x01020304 && parsed.capture_time_ms == 0x0a0b0c0d &&
              parsed.access_unit_seq == 0x11121314 && parsed.payload_offset == 16,
          "video meta fields and unknown flags");
    const std::array<uint8_t, 2> malformed = {0x53, 0x4d};
    Check(superconnect::wire::ParseVideoMeta(malformed.data(), malformed.size(), &parsed) == SC_OK &&
              parsed.result == SC_VIDEO_META_MALFORMED,
          "video meta malformed is sticky");
    const std::array<uint8_t, 24> meta_v2 = {
        0x53, 0x4d, 0x02, 0x03, 0xa8, 0xa7, 0xa6, 0xa5, 0xa4, 0xa3, 0xa2, 0xa1,
        0x04, 0x03, 0x02, 0x01, 0x0d, 0x0c, 0x0b, 0x0a, 0x14, 0x13, 0x12, 0x11,
    };
    Check(superconnect::wire::ParseVideoMeta(meta_v2.data(), meta_v2.size(), &parsed) == SC_OK &&
              parsed.result == SC_VIDEO_META_VALID && parsed.payload_offset == 24 &&
              parsed.stream_epoch == 0xa1a2a3a4a5a6a7a8ULL,
          "video meta v2 64-bit epoch");
}

} // namespace

int main() {
    Check(sc_harmony_wire_active_marker_v1() == SC_API_VERSION_V1, "active ABI marker");
    TestFrameCodec();
    TestInputAndVideoMeta();
    if (failures == 0) {
        std::puts("PASS: Harmony active wire bridge");
    }
    return failures == 0 ? 0 : 1;
}
