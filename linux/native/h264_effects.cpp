#include "linux_media_internal.hpp"

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavutil/error.h>
#include <libavutil/opt.h>
#include <libswscale/swscale.h>
}

#include <algorithm>
#include <cstring>
#include <limits>

using sc_linux_media::fail;
using sc_linux_media::guarded;

struct ScLinuxH264EncoderV1 {
    AVCodecContext *context = nullptr;
    AVFrame *frame = nullptr;
    SwsContext *scale = nullptr;
    uint32_t width = 0;
    uint32_t height = 0;
    int64_t last_pts = -1;
};

struct ScLinuxH264DecoderV1 {
    AVCodecContext *context = nullptr;
    AVFrame *frame = nullptr;
    SwsContext *scale = nullptr;
};

namespace {
void wipe_packet(AVPacket *packet) {
    if (!packet || !packet->data || packet->size <= 0) return;
    if (av_packet_make_writable(packet) < 0) return;
    const size_t size = static_cast<size_t>(packet->size) + AV_INPUT_BUFFER_PADDING_SIZE;
    sc_linux_media::wipe_bytes(packet->data, size);
}

void wipe_yuv_frame(AVFrame *frame) {
    if (!frame || !frame->data[0] || frame->width <= 0 || frame->height <= 0) return;
    if (av_frame_make_writable(frame) < 0) return;
    const int rows[3] = {frame->height, (frame->height + 1) / 2, (frame->height + 1) / 2};
    for (int plane = 0; plane < 3; ++plane) {
        if (frame->data[plane] && frame->linesize[plane] > 0) {
            const uint64_t bytes = static_cast<uint64_t>(frame->linesize[plane]) * rows[plane];
            if (bytes <= sc_linux_media::kMaxFrameBytes) {
                sc_linux_media::wipe_bytes(frame->data[plane], static_cast<size_t>(bytes));
            }
        }
    }
}

void release_encoder(ScLinuxH264EncoderV1 *encoder) {
    if (!encoder) return;
    if (encoder->scale) sws_freeContext(encoder->scale);
    if (encoder->frame) {
        wipe_yuv_frame(encoder->frame);
        av_frame_free(&encoder->frame);
    }
    avcodec_free_context(&encoder->context);
    delete encoder;
}

void release_decoder(ScLinuxH264DecoderV1 *decoder) {
    if (!decoder) return;
    if (decoder->scale) sws_freeContext(decoder->scale);
    av_frame_free(&decoder->frame);
    avcodec_free_context(&decoder->context);
    delete decoder;
}
}

extern "C" int32_t sc_linux_h264_encoder_create_v1(uint32_t width,
                                                      uint32_t height,
                                                      uint32_t fps_num,
                                                      uint32_t fps_den,
                                                      uint32_t bitrate_bps,
                                                      ScLinuxH264EncoderV1 **out_encoder) {
    return guarded([&]() -> int32_t {
        if (!out_encoder) return fail(SC_LINUX_MEDIA_INVALID_V1, "null H.264 encoder output");
        *out_encoder = nullptr;
        const uint64_t fps_scaled = static_cast<uint64_t>(fps_num);
        if (width == 0 || height == 0 || width > sc_linux_media::kMaxDimension ||
            height > sc_linux_media::kMaxDimension || (width & 1u) || (height & 1u) ||
            fps_num == 0 || fps_den == 0 || fps_num > 120000u || fps_den > 1000u ||
            fps_scaled < fps_den || fps_scaled > static_cast<uint64_t>(fps_den) * 120u ||
            bitrate_bps < 64000u || bitrate_bps > 50000000u) {
            return fail(SC_LINUX_MEDIA_INVALID_V1, "invalid H.264 dimensions, frame rate, or bitrate");
        }
        const AVCodec *codec = avcodec_find_encoder_by_name("libx264");
        if (!codec) return fail(SC_LINUX_MEDIA_UNSUPPORTED_V1, "FFmpeg libx264 encoder is unavailable");
        auto *encoder = new ScLinuxH264EncoderV1();
        encoder->width = width;
        encoder->height = height;
        encoder->context = avcodec_alloc_context3(codec);
        if (!encoder->context) {
            release_encoder(encoder);
            return fail(SC_LINUX_MEDIA_ERROR_V1, "could not allocate H.264 encoder context");
        }
        AVCodecContext *context = encoder->context;
        context->width = static_cast<int>(width);
        context->height = static_cast<int>(height);
        context->time_base = AVRational{static_cast<int>(fps_den), static_cast<int>(fps_num)};
        context->framerate = AVRational{static_cast<int>(fps_num), static_cast<int>(fps_den)};
        context->bit_rate = bitrate_bps;
        context->gop_size = std::max(1, std::min(240,
            static_cast<int>((static_cast<uint64_t>(fps_num) * 2u) / fps_den)));
        context->max_b_frames = 0;
        context->thread_count = 1;
        context->flags |= AV_CODEC_FLAG_LOW_DELAY;
        context->pix_fmt = AV_PIX_FMT_YUV420P;
        context->color_range = AVCOL_RANGE_MPEG;
        AVDictionary *options = nullptr;
        av_dict_set(&options, "preset", "ultrafast", 0);
        av_dict_set(&options, "tune", "zerolatency", 0);
        av_dict_set(&options, "x264-params",
                    "annexb=1:repeat-headers=1:scenecut=0:bframes=0:rc-lookahead=0:sync-lookahead=0:open-gop=0",
                    0);
        av_dict_set(&options, "forced-idr", "1", 0);
        int result = avcodec_open2(context, codec, &options);
        av_dict_free(&options);
        if (result < 0) {
            release_encoder(encoder);
            return sc_linux_media::fail_av(result, "opening low-delay libx264 encoder");
        }
        encoder->frame = av_frame_alloc();
        if (!encoder->frame) {
            release_encoder(encoder);
            return fail(SC_LINUX_MEDIA_ERROR_V1, "could not allocate H.264 input frame");
        }
        encoder->frame->format = context->pix_fmt;
        encoder->frame->width = context->width;
        encoder->frame->height = context->height;
        result = av_frame_get_buffer(encoder->frame, 32);
        if (result < 0) {
            release_encoder(encoder);
            return sc_linux_media::fail_av(result, "allocating H.264 input planes");
        }
        encoder->scale = sws_getContext(context->width, context->height, AV_PIX_FMT_BGRA,
                                        context->width, context->height, context->pix_fmt,
                                        SWS_FAST_BILINEAR, nullptr, nullptr, nullptr);
        if (!encoder->scale) {
            release_encoder(encoder);
            return fail(SC_LINUX_MEDIA_ERROR_V1, "could not configure BGRA-to-YUV conversion");
        }
        *out_encoder = encoder;
        return SC_LINUX_MEDIA_OK_V1;
    });
}

extern "C" int32_t sc_linux_h264_encode_bgra_v1(ScLinuxH264EncoderV1 *encoder,
                                                  const ScLinuxBgraFrameV1 *frame,
                                                  int64_t pts,
                                                  uint32_t force_idr,
                                                  ScLinuxH264PacketV1 *out_packet) {
    return guarded([&]() -> int32_t {
        if (!encoder || !out_packet || pts < 0 || force_idr > 1u) {
            return fail(SC_LINUX_MEDIA_INVALID_V1, "invalid H.264 encode arguments");
        }
        std::memset(out_packet, 0, sizeof(*out_packet));
        const int32_t valid = sc_linux_media::validate_bgra_frame(frame);
        if (valid != SC_LINUX_MEDIA_OK_V1) return valid;
        if (frame->width != encoder->width || frame->height != encoder->height ||
            pts <= encoder->last_pts) {
            return fail(SC_LINUX_MEDIA_INVALID_V1, "encoder frame size or PTS is not increasing");
        }
        int result = av_frame_make_writable(encoder->frame);
        if (result < 0) return sc_linux_media::fail_av(result, "preparing H.264 input frame");
        const uint8_t *source[4] = {frame->data, nullptr, nullptr, nullptr};
        const int source_stride[4] = {static_cast<int>(frame->stride), 0, 0, 0};
        result = sws_scale(encoder->scale, source, source_stride, 0,
                           static_cast<int>(frame->height), encoder->frame->data,
                           encoder->frame->linesize);
        if (result != static_cast<int>(encoder->height)) {
            return fail(SC_LINUX_MEDIA_ERROR_V1, "BGRA-to-YUV conversion returned an incomplete frame");
        }
        encoder->frame->pts = pts;
        encoder->frame->pict_type = force_idr ? AV_PICTURE_TYPE_I : AV_PICTURE_TYPE_NONE;
        AVPacket *packet = av_packet_alloc();
        if (!packet) return fail(SC_LINUX_MEDIA_ERROR_V1, "could not allocate H.264 output packet");
        result = avcodec_send_frame(encoder->context, encoder->frame);
        if (result < 0) {
            av_packet_free(&packet);
            return sc_linux_media::fail_av(result, "submitting H.264 input frame");
        }
        encoder->last_pts = pts;
        result = avcodec_receive_packet(encoder->context, packet);
        if (result == AVERROR(EAGAIN) || result == AVERROR_EOF) {
            av_packet_free(&packet);
            return SC_LINUX_MEDIA_AGAIN_V1;
        }
        if (result < 0) {
            av_packet_free(&packet);
            return sc_linux_media::fail_av(result, "receiving H.264 access unit");
        }
        if (packet->size <= 0 || static_cast<uint64_t>(packet->size) > sc_linux_media::kMaxPacketBytes) {
            wipe_packet(packet);
            av_packet_free(&packet);
            return fail(SC_LINUX_MEDIA_INVALID_V1, "encoded H.264 access unit exceeds bounds");
        }
        uint8_t *copy = sc_linux_media::allocate_sensitive(static_cast<size_t>(packet->size));
        if (!copy) {
            wipe_packet(packet);
            av_packet_free(&packet);
            return fail(SC_LINUX_MEDIA_ERROR_V1, "could not allocate owned H.264 access unit");
        }
        std::memcpy(copy, packet->data, static_cast<size_t>(packet->size));
        out_packet->data = copy;
        out_packet->size = static_cast<uint64_t>(packet->size);
        out_packet->pts = packet->pts == AV_NOPTS_VALUE ? pts : packet->pts;
        out_packet->flags = (packet->flags & AV_PKT_FLAG_KEY)
            ? static_cast<uint32_t>(SC_LINUX_H264_KEY_FRAME_V1) : 0u;
        wipe_packet(packet);
        av_packet_free(&packet);
        return SC_LINUX_MEDIA_OK_V1;
    });
}

extern "C" void sc_linux_h264_encoder_destroy_v1(ScLinuxH264EncoderV1 *encoder) {
    release_encoder(encoder);
}

extern "C" int32_t sc_linux_h264_decoder_create_v1(ScLinuxH264DecoderV1 **out_decoder) {
    return guarded([&]() -> int32_t {
        if (!out_decoder) return fail(SC_LINUX_MEDIA_INVALID_V1, "null H.264 decoder output");
        *out_decoder = nullptr;
        const AVCodec *codec = avcodec_find_decoder(AV_CODEC_ID_H264);
        if (!codec) return fail(SC_LINUX_MEDIA_UNSUPPORTED_V1, "FFmpeg H.264 decoder is unavailable");
        auto *decoder = new ScLinuxH264DecoderV1();
        decoder->context = avcodec_alloc_context3(codec);
        if (!decoder->context) {
            release_decoder(decoder);
            return fail(SC_LINUX_MEDIA_ERROR_V1, "could not allocate H.264 decoder context");
        }
        decoder->context->flags |= AV_CODEC_FLAG_LOW_DELAY;
        decoder->context->thread_count = 1;
        decoder->context->pkt_timebase = AVRational{1, 1};
        int result = avcodec_open2(decoder->context, codec, nullptr);
        if (result < 0) {
            release_decoder(decoder);
            return sc_linux_media::fail_av(result, "opening H.264 decoder");
        }
        decoder->frame = av_frame_alloc();
        if (!decoder->frame) {
            release_decoder(decoder);
            return fail(SC_LINUX_MEDIA_ERROR_V1, "could not allocate H.264 decoded frame");
        }
        *out_decoder = decoder;
        return SC_LINUX_MEDIA_OK_V1;
    });
}

extern "C" int32_t sc_linux_h264_decode_v1(ScLinuxH264DecoderV1 *decoder,
                                             const uint8_t *annexb,
                                             uint64_t annexb_size,
                                             int64_t pts,
                                             ScLinuxBgraFrameV1 *out_frame,
                                             int64_t *out_frame_pts,
                                             uint32_t *out_key_frame) {
    return guarded([&]() -> int32_t {
        if (!decoder || !annexb || annexb_size == 0 ||
            annexb_size > sc_linux_media::kMaxPacketBytes || pts < 0 ||
            !out_frame || !out_frame_pts || !out_key_frame) {
            return fail(SC_LINUX_MEDIA_INVALID_V1, "invalid H.264 decode arguments");
        }
        std::memset(out_frame, 0, sizeof(*out_frame));
        *out_frame_pts = -1;
        *out_key_frame = 0;
        AVPacket *packet = av_packet_alloc();
        if (!packet) return fail(SC_LINUX_MEDIA_ERROR_V1, "could not allocate H.264 input packet");
        int result = av_new_packet(packet, static_cast<int>(annexb_size));
        if (result < 0) {
            av_packet_free(&packet);
            return sc_linux_media::fail_av(result, "allocating H.264 input access unit");
        }
        std::memcpy(packet->data, annexb, static_cast<size_t>(annexb_size));
        packet->pts = pts;
        packet->dts = pts;
        packet->duration = 1;
        result = avcodec_send_packet(decoder->context, packet);
        wipe_packet(packet);
        av_packet_free(&packet);
        if (result < 0) return sc_linux_media::fail_av(result, "submitting H.264 access unit");
        result = avcodec_receive_frame(decoder->context, decoder->frame);
        if (result == AVERROR(EAGAIN) || result == AVERROR_EOF) return SC_LINUX_MEDIA_AGAIN_V1;
        if (result < 0) return sc_linux_media::fail_av(result, "receiving decoded H.264 frame");
        const int width = decoder->frame->width;
        const int height = decoder->frame->height;
        if (width <= 0 || height <= 0 || width > static_cast<int>(sc_linux_media::kMaxDimension) ||
            height > static_cast<int>(sc_linux_media::kMaxDimension)) {
            av_frame_unref(decoder->frame);
            return fail(SC_LINUX_MEDIA_INVALID_V1, "decoded H.264 dimensions exceed bounds");
        }
        const uint64_t stride = static_cast<uint64_t>(width) * 4u;
        const uint64_t size = stride * static_cast<uint64_t>(height);
        if (size > sc_linux_media::kMaxFrameBytes) {
            av_frame_unref(decoder->frame);
            return fail(SC_LINUX_MEDIA_INVALID_V1, "decoded BGRA frame exceeds bounds");
        }
        decoder->scale = sws_getCachedContext(decoder->scale, width, height,
            static_cast<AVPixelFormat>(decoder->frame->format), width, height, AV_PIX_FMT_BGRA,
            SWS_BILINEAR, nullptr, nullptr, nullptr);
        if (!decoder->scale) {
            av_frame_unref(decoder->frame);
            return fail(SC_LINUX_MEDIA_ERROR_V1, "could not configure decoded BGRA conversion");
        }
        uint8_t *pixels = sc_linux_media::allocate_sensitive(static_cast<size_t>(size));
        if (!pixels) {
            av_frame_unref(decoder->frame);
            return fail(SC_LINUX_MEDIA_ERROR_V1, "could not allocate decoded BGRA frame");
        }
        uint8_t *destination[4] = {pixels, nullptr, nullptr, nullptr};
        const int destination_stride[4] = {static_cast<int>(stride), 0, 0, 0};
        result = sws_scale(decoder->scale,
            const_cast<const uint8_t **>(decoder->frame->data), decoder->frame->linesize,
            0, height, destination, destination_stride);
        if (result != height) {
            sc_linux_media::free_sensitive(pixels);
            av_frame_unref(decoder->frame);
            return fail(SC_LINUX_MEDIA_ERROR_V1, "decoded BGRA conversion returned an incomplete frame");
        }
        int64_t correlated_pts = decoder->frame->best_effort_timestamp;
        if (correlated_pts == AV_NOPTS_VALUE) correlated_pts = decoder->frame->pts;
        if (correlated_pts == AV_NOPTS_VALUE) correlated_pts = pts;
        *out_frame_pts = correlated_pts;
        *out_key_frame = (decoder->frame->flags & AV_FRAME_FLAG_KEY) ? 1u : 0u;
        out_frame->data = pixels;
        out_frame->size = size;
        out_frame->width = static_cast<uint32_t>(width);
        out_frame->height = static_cast<uint32_t>(height);
        out_frame->stride = static_cast<uint32_t>(stride);
        out_frame->captured_monotonic_ns = sc_linux_media::monotonic_ns();
        av_frame_unref(decoder->frame);
        return SC_LINUX_MEDIA_OK_V1;
    });
}

extern "C" void sc_linux_h264_decoder_destroy_v1(ScLinuxH264DecoderV1 *decoder) {
    release_decoder(decoder);
}
