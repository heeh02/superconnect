#ifndef SUPERCONNECT_LINUX_MEDIA_V1_H
#define SUPERCONNECT_LINUX_MEDIA_V1_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ScLinuxX11V1 ScLinuxX11V1;
typedef struct ScLinuxH264EncoderV1 ScLinuxH264EncoderV1;
typedef struct ScLinuxH264DecoderV1 ScLinuxH264DecoderV1;

enum {
    SC_LINUX_MEDIA_OK_V1 = 0,
    SC_LINUX_MEDIA_AGAIN_V1 = 1,
    SC_LINUX_MEDIA_INVALID_V1 = -1,
    SC_LINUX_MEDIA_ERROR_V1 = -2,
    SC_LINUX_MEDIA_UNSUPPORTED_V1 = -3
};

enum {
    SC_LINUX_X11_CLOSE_V1 = 1,
    SC_LINUX_X11_KEY_V1 = 2,
    SC_LINUX_X11_RESIZE_V1 = 3
};

enum {
    SC_LINUX_H264_KEY_FRAME_V1 = 1u
};

typedef struct ScLinuxX11EventV1 {
    uint32_t kind;
    uint32_t width;
    uint32_t height;
    uint64_t window_id;
    uint64_t key_sym;
} ScLinuxX11EventV1;

typedef struct ScLinuxBgraFrameV1 {
    uint8_t *data;
    uint64_t size;
    uint32_t width;
    uint32_t height;
    uint32_t stride;
    uint64_t captured_monotonic_ns;
} ScLinuxBgraFrameV1;

typedef struct ScLinuxH264PacketV1 {
    uint8_t *data;
    uint64_t size;
    int64_t pts;
    uint32_t flags;
} ScLinuxH264PacketV1;

/* The error text is thread-local and remains valid until the next ABI call. */
const char *sc_linux_media_last_error_v1(void);

int32_t sc_linux_x11_open_v1(ScLinuxX11V1 **out_x11);
void sc_linux_x11_close_v1(ScLinuxX11V1 *x11);
int32_t sc_linux_x11_window_create_v1(ScLinuxX11V1 *x11,
                                      const uint8_t *title_utf8,
                                      uint64_t title_len,
                                      uint32_t width,
                                      uint32_t height,
                                      uint64_t *out_window_id);
int32_t sc_linux_x11_window_set_title_v1(ScLinuxX11V1 *x11,
                                         uint64_t window_id,
                                         const uint8_t *title_utf8,
                                         uint64_t title_len);
int32_t sc_linux_x11_window_set_status_v1(ScLinuxX11V1 *x11,
                                          uint64_t window_id,
                                          const uint8_t *status_utf8,
                                          uint64_t status_len);
int32_t sc_linux_x11_window_destroy_v1(ScLinuxX11V1 *x11,
                                       uint64_t window_id);
/* Nonblocking: returns AGAIN when no close, key, or resize event is queued. */
int32_t sc_linux_x11_poll_event_v1(ScLinuxX11V1 *x11,
                                   ScLinuxX11EventV1 *out_event);
/* Capture only the explicitly named, mapped non-root X11 window. */
int32_t sc_linux_x11_capture_bgra_v1(ScLinuxX11V1 *x11,
                                     uint64_t window_id,
                                     ScLinuxBgraFrameV1 *out_frame);
/* Fits the full frame with aspect-preserving scaling/letterbox; returns on XFlush. */
int32_t sc_linux_x11_present_bgra_v1(ScLinuxX11V1 *x11,
                                     uint64_t window_id,
                                     const ScLinuxBgraFrameV1 *frame);
void sc_linux_bgra_frame_free_v1(ScLinuxBgraFrameV1 *frame);

int32_t sc_linux_h264_encoder_create_v1(uint32_t width,
                                        uint32_t height,
                                        uint32_t fps_num,
                                        uint32_t fps_den,
                                        uint32_t bitrate_bps,
                                        ScLinuxH264EncoderV1 **out_encoder);
/* Input PTS uses the encoder's fps time base; force_idr requests repeated SPS/PPS. */
int32_t sc_linux_h264_encode_bgra_v1(ScLinuxH264EncoderV1 *encoder,
                                     const ScLinuxBgraFrameV1 *frame,
                                     int64_t pts,
                                     uint32_t force_idr,
                                     ScLinuxH264PacketV1 *out_packet);
void sc_linux_h264_encoder_destroy_v1(ScLinuxH264EncoderV1 *encoder);
void sc_linux_h264_packet_free_v1(ScLinuxH264PacketV1 *packet);

int32_t sc_linux_h264_decoder_create_v1(ScLinuxH264DecoderV1 **out_decoder);
/* Input must be one complete Annex-B access unit; AGAIN means no frame yet. */
int32_t sc_linux_h264_decode_v1(ScLinuxH264DecoderV1 *decoder,
                                const uint8_t *annexb,
                                uint64_t annexb_size,
                                int64_t pts,
                                ScLinuxBgraFrameV1 *out_frame,
                                int64_t *out_frame_pts,
                                uint32_t *out_key_frame);
void sc_linux_h264_decoder_destroy_v1(ScLinuxH264DecoderV1 *decoder);

#ifdef __cplusplus
}
#endif

#endif
