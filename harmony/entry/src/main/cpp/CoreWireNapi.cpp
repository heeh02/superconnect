#include "CoreWireNapi.h"

#include "CoreWireActiveBridge.h"

#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <new>
#include <string>
#include <utility>
#include <vector>

namespace {

struct TypedView {
    void* data = nullptr;
    size_t length = 0;
};

struct DecoderOwner {
    superconnect::wire::FrameDecoder decoder;
};

void SecureZeroBytes(void* value, size_t length) {
    auto* bytes = static_cast<volatile uint8_t*>(value);
    for (size_t index = 0; index < length; ++index) bytes[index] = 0;
}

class ScopedByteVectorZero final {
public:
    explicit ScopedByteVectorZero(std::vector<uint8_t>& value) : value_(&value) {}
    ~ScopedByteVectorZero() {
        if (!value_->empty()) SecureZeroBytes(value_->data(), value_->size());
    }
    ScopedByteVectorZero(const ScopedByteVectorZero&) = delete;
    ScopedByteVectorZero& operator=(const ScopedByteVectorZero&) = delete;
private:
    std::vector<uint8_t>* value_;
};

class ScopedDecodedFramesZero final {
public:
    explicit ScopedDecodedFramesZero(std::vector<superconnect::wire::DecodedFrame>& frames)
        : frames_(&frames) {}
    ~ScopedDecodedFramesZero() {
        for (auto& frame : *frames_) {
            if (!frame.payload.empty()) SecureZeroBytes(frame.payload.data(), frame.payload.size());
        }
    }
    ScopedDecodedFramesZero(const ScopedDecodedFramesZero&) = delete;
    ScopedDecodedFramesZero& operator=(const ScopedDecodedFramesZero&) = delete;
private:
    std::vector<superconnect::wire::DecodedFrame>* frames_;
};

class ScopedCreatedBuffersZero final {
public:
    void Track(void* data, size_t length) { values_.push_back({data, length}); }
    void Commit() { committed_ = true; }
    ~ScopedCreatedBuffersZero() {
        if (committed_) return;
        for (const auto& value : values_) {
            if (value.first != nullptr && value.second != 0) {
                SecureZeroBytes(value.first, value.second);
            }
        }
    }
private:
    bool committed_ = false;
    std::vector<std::pair<void*, size_t>> values_;
};

napi_value Undefined(napi_env env) {
    napi_value value = nullptr;
    napi_get_undefined(env, &value);
    return value;
}

napi_value Throw(napi_env env, const char* message) {
    napi_throw_error(env, nullptr, message);
    return nullptr;
}

napi_value ThrowStatus(napi_env env, const char* operation, ScStatus status) {
    if (status == SC_FRAME_TOO_LARGE || status == SC_DECODER_POISONED) {
        return Throw(env, "frame payload exceeds MAX_FRAME_PAYLOAD");
    }
    const std::string message = std::string("Rust wire ") + operation +
        " failed with status " + std::to_string(status);
    return Throw(env, message.c_str());
}

bool ReadTypedView(napi_env env, napi_value value, napi_typedarray_type expected,
                   size_t element_size, TypedView* output) {
    if (output == nullptr) return false;
    napi_typedarray_type type;
    size_t length = 0;
    void* data = nullptr;
    napi_value array_buffer = nullptr;
    size_t byte_offset = 0;
    if (napi_get_typedarray_info(env, value, &type, &length, &data, &array_buffer,
                                 &byte_offset) != napi_ok || type != expected) {
        return false;
    }
    void* buffer_data = nullptr;
    size_t buffer_length = 0;
    if (napi_get_arraybuffer_info(env, array_buffer, &buffer_data, &buffer_length) != napi_ok ||
        !superconnect::wire::IsValidTypedArrayRange(
            buffer_length, byte_offset, length, element_size)) {
        return false;
    }
    if (length != 0) {
        if (data == nullptr || buffer_data == nullptr ||
            static_cast<uint8_t*>(data) != static_cast<uint8_t*>(buffer_data) + byte_offset) {
            return false;
        }
    }
    output->data = data;
    output->length = length;
    return true;
}

bool ReadUint8View(napi_env env, napi_value value, TypedView* output) {
    return ReadTypedView(env, value, napi_uint8_array, sizeof(uint8_t), output);
}

bool ReadByteNumber(napi_env env, napi_value value, uint8_t* output) {
    double raw = 0;
    if (output == nullptr || napi_get_value_double(env, value, &raw) != napi_ok ||
        !std::isfinite(raw) || std::floor(raw) != raw || raw < 0 || raw > UINT8_MAX) {
        return false;
    }
    *output = static_cast<uint8_t>(raw);
    return true;
}

bool CreateUint8Array(napi_env env, const uint8_t* bytes, size_t length, napi_value* output,
                      void** created_data = nullptr) {
    if (output == nullptr || (length != 0 && bytes == nullptr)) return false;
    napi_value buffer = nullptr;
    void* destination = nullptr;
    if (napi_create_arraybuffer(env, length, &destination, &buffer) != napi_ok ||
        (length != 0 && destination == nullptr)) {
        return false;
    }
    if (length != 0) std::memcpy(destination, bytes, length);
    if (napi_create_typedarray(env, napi_uint8_array, length, buffer, 0, output) != napi_ok) {
        if (length != 0) SecureZeroBytes(destination, length);
        return false;
    }
    if (created_data != nullptr) *created_data = destination;
    return true;
}

bool SetUint32(napi_env env, napi_value object, const char* name, uint32_t raw) {
    napi_value value = nullptr;
    return napi_create_uint32(env, raw, &value) == napi_ok &&
        napi_set_named_property(env, object, name, value) == napi_ok;
}

bool SetBool(napi_env env, napi_value object, const char* name, bool raw) {
    napi_value value = nullptr;
    return napi_get_boolean(env, raw, &value) == napi_ok &&
        napi_set_named_property(env, object, name, value) == napi_ok;
}

DecoderOwner* ReadOwner(napi_env env, napi_value value) {
    void* raw = nullptr;
    if (napi_get_value_external(env, value, &raw) != napi_ok || raw == nullptr) return nullptr;
    auto* owner = static_cast<DecoderOwner*>(raw);
    return owner->decoder.IsOpen() ? owner : nullptr;
}

void FinalizeOwner(napi_env /*env*/, void* data, void* /*hint*/) {
    delete static_cast<DecoderOwner*>(data);
}

napi_value CoreWireAbiVersion(napi_env env, napi_callback_info /*info*/) {
    napi_value value = nullptr;
    napi_create_uint32(env, sc_harmony_wire_active_marker_v1(), &value);
    return value;
}

napi_value CoreEncodeFrame(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3] = {nullptr, nullptr, nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 3) {
        return Throw(env, "coreEncodeFrame requires channel, flags, and Uint8Array");
    }
    uint8_t channel = 0;
    uint8_t flags = 0;
    TypedView payload;
    if (!ReadByteNumber(env, args[0], &channel) || !ReadByteNumber(env, args[1], &flags) ||
        !ReadUint8View(env, args[2], &payload) ||
        payload.length > superconnect::wire::kMaxFramePayload) {
        return Throw(env, "invalid coreEncodeFrame input");
    }
    std::vector<uint8_t> encoded;
    ScopedByteVectorZero encoded_zero(encoded);
    const ScStatus status = superconnect::wire::EncodeFrame(
        channel, flags, static_cast<const uint8_t*>(payload.data), payload.length, &encoded);
    if (status != SC_OK) return ThrowStatus(env, "frame encode", status);
    napi_value output = nullptr;
    return CreateUint8Array(env, encoded.data(), encoded.size(), &output) ? output : nullptr;
}

napi_value CoreFrameDecoderNew(napi_env env, napi_callback_info info) {
    size_t argc = 0;
    if (napi_get_cb_info(env, info, &argc, nullptr, nullptr, nullptr) != napi_ok || argc != 0) {
        return Throw(env, "coreFrameDecoderNew takes no arguments");
    }
    auto* owner = new (std::nothrow) DecoderOwner();
    if (owner == nullptr) return Throw(env, "frame decoder allocation failed");
    if (!owner->decoder.IsOpen()) {
        delete owner;
        return Throw(env, "Rust frame decoder creation failed");
    }
    napi_value value = nullptr;
    if (napi_create_external(env, owner, FinalizeOwner, nullptr, &value) != napi_ok) {
        delete owner;
        return nullptr;
    }
    return value;
}

napi_value CoreFrameDecoderPush(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 2) {
        return Throw(env, "coreFrameDecoderPush requires handle and Uint8Array");
    }
    DecoderOwner* owner = ReadOwner(env, args[0]);
    TypedView input;
    if (owner == nullptr || !ReadUint8View(env, args[1], &input)) {
        return Throw(env, "invalid frame decoder handle or byte view");
    }
    std::vector<superconnect::wire::DecodedFrame> frames;
    ScopedDecodedFramesZero frames_zero(frames);
    const ScStatus status = owner->decoder.Push(
        static_cast<const uint8_t*>(input.data), input.length, &frames);
    if (status != SC_OK) return ThrowStatus(env, "frame decode", status);

    napi_value output = nullptr;
    if (napi_create_array_with_length(env, frames.size(), &output) != napi_ok) return nullptr;
    ScopedCreatedBuffersZero created_payloads;
    for (size_t index = 0; index < frames.size(); ++index) {
        napi_value item = nullptr;
        napi_value channel = nullptr;
        napi_value flags = nullptr;
        napi_value payload = nullptr;
        const auto& frame = frames[index];
        if (napi_create_object(env, &item) != napi_ok ||
            napi_create_uint32(env, frame.channel, &channel) != napi_ok ||
            napi_create_uint32(env, frame.flags, &flags) != napi_ok) {
            return nullptr;
        }
        void* payload_data = nullptr;
        if (!CreateUint8Array(env, frame.payload.data(), frame.payload.size(), &payload,
                              &payload_data)) {
            return nullptr;
        }
        created_payloads.Track(payload_data, frame.payload.size());
        if (
            napi_set_named_property(env, item, "channel", channel) != napi_ok ||
            napi_set_named_property(env, item, "flags", flags) != napi_ok ||
            napi_set_named_property(env, item, "payload", payload) != napi_ok ||
            napi_set_element(env, output, index, item) != napi_ok) {
            return nullptr;
        }
    }
    created_payloads.Commit();
    return output;
}

napi_value CoreFrameDecoderReset(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Throw(env, "coreFrameDecoderReset requires a handle");
    }
    DecoderOwner* owner = ReadOwner(env, args[0]);
    if (owner == nullptr) return Throw(env, "invalid frame decoder handle");
    const ScStatus status = owner->decoder.Reset();
    if (status != SC_OK) return ThrowStatus(env, "frame decoder reset", status);
    return Undefined(env);
}

napi_value CoreFrameDecoderFree(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Throw(env, "coreFrameDecoderFree requires a handle");
    }
    void* raw = nullptr;
    if (napi_get_value_external(env, args[0], &raw) != napi_ok || raw == nullptr) {
        return Throw(env, "invalid frame decoder handle");
    }
    static_cast<DecoderOwner*>(raw)->decoder.Close();
    return Undefined(env);
}

napi_value CoreEncodeInput(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 2) {
        return Throw(env, "coreEncodeInput requires integer and float fields");
    }
    TypedView integer_view;
    TypedView float_view;
    if (!ReadTypedView(env, args[0], napi_uint32_array, sizeof(uint32_t), &integer_view) ||
        integer_view.length != 8 ||
        !ReadTypedView(env, args[1], napi_float32_array, sizeof(float), &float_view) ||
        float_view.length != 7) {
        return Throw(env, "invalid coreEncodeInput fields");
    }
    const auto* integers = static_cast<const uint32_t*>(integer_view.data);
    const auto* floats = static_cast<const float*>(float_view.data);
    if (integers[0] > 7 || integers[1] > 3 || integers[2] > UINT8_MAX ||
        integers[3] > UINT8_MAX || integers[6] > UINT16_MAX || integers[7] > UINT16_MAX) {
        return Throw(env, "input event fields are out of range");
    }
    superconnect::wire::InputFields input = {};
    input.type = static_cast<uint8_t>(integers[0]);
    input.tool = static_cast<uint8_t>(integers[1]);
    input.buttons = static_cast<uint8_t>(integers[2]);
    input.flags = static_cast<uint8_t>(integers[3]);
    input.timestamp_ms = static_cast<uint64_t>(integers[4]) |
        (static_cast<uint64_t>(integers[5]) << 32U);
    input.key_code = static_cast<uint16_t>(integers[6]);
    input.pointer_id = static_cast<uint16_t>(integers[7]);
    input.x = floats[0];
    input.y = floats[1];
    input.pressure = floats[2];
    input.tilt_x = floats[3];
    input.tilt_y = floats[4];
    input.scroll_x = floats[5];
    input.scroll_y = floats[6];
    std::array<uint8_t, 44> encoded = {};
    const ScStatus status = superconnect::wire::EncodeInput(input, &encoded);
    if (status != SC_OK) return ThrowStatus(env, "input encode", status);
    napi_value output = nullptr;
    return CreateUint8Array(env, encoded.data(), encoded.size(), &output) ? output : nullptr;
}

napi_value CoreParseVideoMeta(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Throw(env, "coreParseVideoMeta requires Uint8Array");
    }
    TypedView input;
    if (!ReadUint8View(env, args[0], &input)) return Throw(env, "invalid video metadata byte view");
    superconnect::wire::VideoMetaDecode decoded = {};
    const ScStatus status = superconnect::wire::ParseVideoMeta(
        static_cast<const uint8_t*>(input.data), input.length, &decoded);
    if (status != SC_OK) return ThrowStatus(env, "video metadata parse", status);

    napi_value output = nullptr;
    if (napi_create_object(env, &output) != napi_ok ||
        !SetUint32(env, output, "result", decoded.result) ||
        !SetUint32(env, output, "version", decoded.wire_version) ||
        !SetBool(env, output, "isSynthetic", decoded.is_synthetic) ||
        !SetBool(env, output, "isKeyframe", decoded.is_keyframe) ||
        !SetUint32(env, output, "sourceFrameID", decoded.source_frame_id) ||
        !SetUint32(env, output, "captureTimeMs", decoded.capture_time_ms) ||
        !SetUint32(env, output, "accessUnitSeq", decoded.access_unit_seq) ||
        !SetUint32(env, output, "payloadOffset", decoded.payload_offset) ||
        !SetUint32(env, output, "streamEpochLo", static_cast<uint32_t>(decoded.stream_epoch)) ||
        !SetUint32(env, output, "streamEpochHi", static_cast<uint32_t>(decoded.stream_epoch >> 32U))) {
        return nullptr;
    }
    return output;
}

napi_value CoreEncodeVideoMeta(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Throw(env, "coreEncodeVideoMeta requires Uint32Array fields");
    }
    TypedView fields;
    if (!ReadTypedView(env, args[0], napi_uint32_array, sizeof(uint32_t), &fields) ||
        fields.length != 8) {
        return Throw(env, "invalid video metadata fields");
    }
    const auto* values = static_cast<const uint32_t*>(fields.data);
    if (values[1] > 1 || values[2] > 1) return Throw(env, "invalid video metadata booleans");
    const uint64_t stream_epoch = static_cast<uint64_t>(values[6]) |
        (static_cast<uint64_t>(values[7]) << 32U);
    std::vector<uint8_t> encoded;
    ScopedByteVectorZero encoded_zero(encoded);
    const ScStatus status = superconnect::wire::EncodeVideoMeta(
        values[0], values[1] != 0, values[2] != 0, values[3], values[4], values[5],
        stream_epoch, &encoded);
    if (status != SC_OK) return ThrowStatus(env, "video metadata encode", status);
    napi_value output = nullptr;
    return CreateUint8Array(env, encoded.data(), encoded.size(), &output) ? output : nullptr;
}

} // namespace

void RegisterCoreWireNapi(napi_env env, napi_value exports) {
    napi_property_descriptor descriptors[] = {
        {"coreWireAbiVersion", nullptr, CoreWireAbiVersion, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreEncodeFrame", nullptr, CoreEncodeFrame, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreFrameDecoderNew", nullptr, CoreFrameDecoderNew, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreFrameDecoderPush", nullptr, CoreFrameDecoderPush, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreFrameDecoderReset", nullptr, CoreFrameDecoderReset, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreFrameDecoderFree", nullptr, CoreFrameDecoderFree, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreEncodeInput", nullptr, CoreEncodeInput, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreEncodeVideoMeta", nullptr, CoreEncodeVideoMeta, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreParseVideoMeta", nullptr, CoreParseVideoMeta, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    if (napi_define_properties(env, exports, sizeof(descriptors) / sizeof(descriptors[0]),
                               descriptors) != napi_ok) {
        napi_throw_error(env, nullptr, "failed to register Rust wire NAPI");
    }
}
