#pragma once

#include <stddef.h>
#include <stdint.h>
#include "superconnect_ffi_types.h"

#ifdef __cplusplus
extern "C" {
#endif

enum {
    SC_UDP_VIDEO_HEADER_SIZE = 14,
    SC_UDP_VIDEO_WIRE_VERSION = 2,
    SC_UDP_VIDEO_DEFAULT_PAYLOAD = 1200,
    SC_UDP_VIDEO_PROBE_SIZE = 7,
    SC_UDP_VIDEO_INCOMPLETE = 0,
    SC_UDP_VIDEO_FRAME = 1,
    SC_UDP_VIDEO_STALE = 2,
    SC_UDP_VIDEO_MALFORMED = 3,
};

typedef struct ScUdpVideoPacketInfoV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t frame_seq;
    uint32_t gop_epoch;
    uint16_t fragment_index;
    uint16_t fragment_count;
    uint32_t is_keyframe;
} ScUdpVideoPacketInfoV1;

typedef struct ScUdpVideoBytesViewV1 {
    uint32_t struct_size;
    uint32_t api_version;
    const uint8_t* data;
    size_t length;
    uint32_t is_keyframe;
    uint32_t reserved;
} ScUdpVideoBytesViewV1;

typedef struct ScUdpVideoStateV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t needs_keyframe;
    uint32_t should_request_keyframe;
    uint32_t has_pending_epoch;
    uint32_t reserved;
} ScUdpVideoStateV1;

typedef struct ScUdpVideoPacketBatchV1 ScUdpVideoPacketBatchV1;
typedef struct ScUdpVideoReassemblerV1 ScUdpVideoReassemblerV1;

/* Stateless v2 wire codec. Empty input produces one header-only datagram. A zero max_payload
 * selects one byte, matching the existing adapters. The prefix is logically before frame;
 * neither input is retained. The combined input is limited to 16 MiB and 65535 fragments;
 * a datagram cannot exceed 65535 bytes. Unrepresentable outputs return SC_FRAME_TOO_LARGE. */
ScStatus sc_udp_video_packetize_v1(
    const uint8_t* prefix, size_t prefix_length,
    const uint8_t* frame, size_t frame_length,
    uint32_t frame_seq, uint32_t gop_epoch, uint32_t is_keyframe, size_t max_payload,
    ScUdpVideoPacketBatchV1** output
);
size_t sc_udp_video_packet_batch_count_v1(const ScUdpVideoPacketBatchV1* batch);
/* Packet views borrow batch storage until batch_free; copy before freeing it. */
ScStatus sc_udp_video_packet_batch_get_v1(
    const ScUdpVideoPacketBatchV1* batch, size_t index, ScUdpVideoBytesViewV1* output
);
ScStatus sc_udp_video_packet_batch_free_v1(ScUdpVideoPacketBatchV1* batch);
ScStatus sc_udp_video_packet_parse_v1(
    const uint8_t* bytes, size_t length, ScUdpVideoPacketInfoV1* output
);
ScStatus sc_udp_video_probe_encode_v1(
    uint32_t token, uint8_t* output, size_t capacity, size_t* needed
);
ScStatus sc_udp_video_probe_decode_v1(const uint8_t* bytes, size_t length, uint32_t* token);

/* One serialized owner per session. No socket, timer or platform callback is stored in Core.
 * prepare_epoch holds early frames; activate_epoch follows actual reliable-IDR acceptance.
 * ingest returns one of SC_UDP_VIDEO_* through kind, not a transport/authentication result.
 * Complete outputs must still pass the existing SC-RECORD opener before decoder delivery. */
ScStatus sc_udp_video_reassembler_new_v1(ScUdpVideoReassemblerV1** output);
ScStatus sc_udp_video_reassembler_free_v1(ScUdpVideoReassemblerV1* owner);
ScStatus sc_udp_video_reassembler_reset_v1(ScUdpVideoReassemblerV1* owner);
ScStatus sc_udp_video_reassembler_prepare_epoch_v1(
    ScUdpVideoReassemblerV1* owner, uint32_t epoch, uint32_t has_first_sequence,
    uint32_t first_sequence
);
/* activated is zero when no epoch was pending. Drain next_frame after activation or FRAME.
 * One datagram can complete several contiguous frames. Drain all of them before the next ingest;
 * completed frames do not need a later datagram to become available. */
ScStatus sc_udp_video_reassembler_activate_epoch_v1(
    ScUdpVideoReassemblerV1* owner, uint32_t* activated
);
ScStatus sc_udp_video_reassembler_ingest_v1(
    ScUdpVideoReassemblerV1* owner, const uint8_t* bytes, size_t length, uint32_t* kind
);
/* SC_NO_FRAME means the output queue is empty. A successful view borrows owner storage until
 * the next mutating call (including next_frame), reset or free. Copy it before that call. */
ScStatus sc_udp_video_reassembler_next_frame_v1(
    ScUdpVideoReassemblerV1* owner, ScUdpVideoBytesViewV1* output
);
ScStatus sc_udp_video_reassembler_state_v1(
    const ScUdpVideoReassemblerV1* owner, ScUdpVideoStateV1* output
);

#ifdef __cplusplus
}
#endif
