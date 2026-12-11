#include "CoreWireActiveBridge.h"

#include <algorithm>
#include <cstring>
#include <new>
#include <utility>

extern "C" uint32_t sc_harmony_wire_active_marker_v1(void) {
    return sc_core_abi_version_v1();
}

namespace superconnect::wire {

bool IsValidTypedArrayRange(size_t buffer_length, size_t byte_offset,
                            size_t element_length, size_t element_size) {
    return element_size != 0 && byte_offset <= buffer_length &&
        element_length <= (buffer_length - byte_offset) / element_size;
}

ScStatus EncodeFrame(uint8_t channel, uint8_t flags, const uint8_t* payload,
                     size_t payload_length, std::vector<uint8_t>* output) {
    if (output == nullptr || payload_length > kMaxFramePayload ||
        (payload_length != 0 && payload == nullptr)) {
        return SC_INVALID_ARGUMENT;
    }
    try {
        output->assign(kFrameHeaderSize + payload_length, 0);
    } catch (const std::bad_alloc&) {
        return SC_INTERNAL_ERROR;
    }
    ScFrameV1 frame = {};
    frame.struct_size = sizeof(frame);
    frame.api_version = SC_API_VERSION_V1;
    frame.channel = channel;
    frame.flags = flags;
    frame.payload = payload;
    frame.payload_length = payload_length;
    size_t needed = 0;
    const ScStatus status = sc_frame_encode_v1(&frame, output->data(), output->size(), &needed);
    if (status != SC_OK || needed != output->size()) {
        output->clear();
        return status == SC_OK ? SC_INTERNAL_ERROR : status;
    }
    return SC_OK;
}

ScStatus EncodeInput(const InputFields& input, std::array<uint8_t, 44>* output) {
    if (output == nullptr) return SC_INVALID_ARGUMENT;
    ScInputEventV1 event = {};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = input.type;
    event.tool = input.tool;
    event.buttons = input.buttons;
    event.flags = input.flags;
    event.timestamp_ms = input.timestamp_ms;
    event.x = input.x;
    event.y = input.y;
    event.pressure = input.pressure;
    event.tilt_x = input.tilt_x;
    event.tilt_y = input.tilt_y;
    event.scroll_x = input.scroll_x;
    event.scroll_y = input.scroll_y;
    event.key_code = input.key_code;
    event.pointer_id = input.pointer_id;
    size_t needed = 0;
    const ScStatus status = sc_input_encode_v1(&event, output->data(), output->size(), &needed);
    return status == SC_OK && needed != output->size() ? SC_INTERNAL_ERROR : status;
}

ScStatus EncodeVideoMeta(uint32_t wire_version, bool is_synthetic, bool is_keyframe,
                         uint32_t source_frame_id, uint32_t capture_time_ms,
                         uint32_t access_unit_seq, uint64_t stream_epoch,
                         std::vector<uint8_t>* output) {
    if (output == nullptr || wire_version < 1 || wire_version > 2 ||
        source_frame_id == 0 || access_unit_seq == 0 ||
        (wire_version == 2 && stream_epoch == 0)) return SC_INVALID_ARGUMENT;
    ScVideoMetaV1 input = {};
    input.struct_size = sizeof(input);
    input.api_version = SC_API_VERSION_V1;
    input.wire_version = wire_version;
    input.is_synthetic = is_synthetic ? 1U : 0U;
    input.is_keyframe = is_keyframe ? 1U : 0U;
    input.source_frame_id = source_frame_id;
    input.capture_time_ms = capture_time_ms;
    input.access_unit_seq = access_unit_seq;
    input.stream_epoch = stream_epoch;
    size_t needed = 0;
    ScStatus status = sc_video_meta_encode_v1(&input, nullptr, 0, &needed);
    if (status != SC_BUFFER_TOO_SMALL || needed != (wire_version == 2 ? 24U : 16U)) {
        return status == SC_OK ? SC_INTERNAL_ERROR : status;
    }
    try { output->assign(needed, 0); } catch (const std::bad_alloc&) { return SC_INTERNAL_ERROR; }
    status = sc_video_meta_encode_v1(&input, output->data(), output->size(), &needed);
    if (status != SC_OK || needed != output->size()) {
        output->clear();
        return status == SC_OK ? SC_INTERNAL_ERROR : status;
    }
    return SC_OK;
}

ScStatus ParseVideoMeta(const uint8_t* bytes, size_t length, VideoMetaDecode* output) {
    if (output == nullptr || (length != 0 && bytes == nullptr)) return SC_INVALID_ARGUMENT;
    ScVideoMetaDecodeV1 decoded = {};
    decoded.struct_size = sizeof(decoded);
    decoded.api_version = SC_API_VERSION_V1;
    const ScStatus status = sc_video_meta_decode_v1(bytes, length, &decoded);
    if (status != SC_OK) return status;
    output->result = decoded.result;
    output->wire_version = decoded.wire_version;
    output->is_synthetic = decoded.is_synthetic == 1;
    output->is_keyframe = decoded.is_keyframe == 1;
    output->source_frame_id = decoded.source_frame_id;
    output->capture_time_ms = decoded.capture_time_ms;
    output->access_unit_seq = decoded.access_unit_seq;
    output->payload_offset = decoded.payload_offset;
    output->stream_epoch = decoded.stream_epoch;
    return SC_OK;
}

FrameDecoder::FrameDecoder() {
    ScFrameDecoderConfigV1 config = {};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.max_buffered_bytes = 0;
    if (sc_frame_decoder_new_v1(&config, &decoder_) != SC_OK) decoder_ = nullptr;
}

FrameDecoder::~FrameDecoder() {
    Close();
}

ScStatus FrameDecoder::PushSlice(const uint8_t* bytes, size_t length) {
    if (decoder_ == nullptr || (length != 0 && bytes == nullptr)) return SC_INVALID_ARGUMENT;
    return sc_frame_decoder_push_v1(decoder_, bytes, length);
}

ScStatus FrameDecoder::Drain(std::vector<DecodedFrame>* output) {
    while (true) {
        ScFrameViewV1 view = {};
        view.struct_size = sizeof(view);
        view.api_version = SC_API_VERSION_V1;
        const ScStatus next = sc_frame_decoder_next_v1(decoder_, &view);
        if (next == SC_NO_FRAME) return SC_OK;
        if (next != SC_OK) return next;
        try {
            DecodedFrame frame;
            frame.channel = view.channel;
            frame.flags = view.flags;
            if (view.payload_length != 0) {
                if (view.payload == nullptr) return SC_INTERNAL_ERROR;
                frame.payload.assign(view.payload, view.payload + view.payload_length);
            }
            output->push_back(std::move(frame));
        } catch (const std::bad_alloc&) {
            static_cast<void>(Reset());
            return SC_INTERNAL_ERROR;
        }
        const ScStatus consumed = sc_frame_decoder_consume_v1(decoder_, view.generation);
        if (consumed != SC_OK) return consumed;
    }
}

ScStatus FrameDecoder::Push(const uint8_t* bytes, size_t length,
                            std::vector<DecodedFrame>* output) {
    if (decoder_ == nullptr || output == nullptr || (length != 0 && bytes == nullptr)) {
        return SC_INVALID_ARGUMENT;
    }
    if (length == 0) {
        const ScStatus pushed = PushSlice(nullptr, 0);
        return pushed == SC_OK ? Drain(output) : pushed;
    }

    size_t offset = 0;
    while (offset < length) {
        if (payload_remaining_ != 0) {
            const size_t take = std::min(payload_remaining_, length - offset);
            const ScStatus pushed = PushSlice(bytes + offset, take);
            if (pushed != SC_OK) return pushed;
            offset += take;
            payload_remaining_ -= take;
            if (payload_remaining_ == 0) {
                const ScStatus drained = Drain(output);
                if (drained != SC_OK) return drained;
            }
            continue;
        }

        const size_t take = std::min(kFrameHeaderSize - header_length_, length - offset);
        std::memcpy(header_.data() + header_length_, bytes + offset, take);
        const ScStatus pushed = PushSlice(bytes + offset, take);
        if (pushed != SC_OK) return pushed;
        header_length_ += take;
        offset += take;
        if (header_length_ != kFrameHeaderSize) continue;

        payload_remaining_ = static_cast<size_t>(header_[2]) |
            (static_cast<size_t>(header_[3]) << 8U) |
            (static_cast<size_t>(header_[4]) << 16U) |
            (static_cast<size_t>(header_[5]) << 24U);
        header_length_ = 0;
        if (payload_remaining_ > kMaxFramePayload) {
            return Drain(output);
        }
        if (payload_remaining_ == 0) {
            const ScStatus drained = Drain(output);
            if (drained != SC_OK) return drained;
        }
    }
    return SC_OK;
}

ScStatus FrameDecoder::Reset() {
    if (decoder_ == nullptr) return SC_INVALID_ARGUMENT;
    const ScStatus status = sc_frame_decoder_reset_v1(decoder_);
    if (status == SC_OK) {
        header_length_ = 0;
        payload_remaining_ = 0;
    }
    return status;
}

void FrameDecoder::Close() {
    if (decoder_ != nullptr) {
        static_cast<void>(sc_frame_decoder_free_v1(decoder_));
        decoder_ = nullptr;
    }
    header_length_ = 0;
    payload_remaining_ = 0;
}

} // namespace superconnect::wire
