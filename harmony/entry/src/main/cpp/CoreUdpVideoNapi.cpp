#include "CoreUdpVideoNapi.h"

#include "CoreUdpVideoActiveBridge.h"

#include <cmath>
#include <cstdint>
#include <cstring>
#include <limits>
#include <new>
#include <string>
#include <vector>

namespace {

using superconnect::udp_video::ReassemblerOwner;

struct ByteView {
    const std::uint8_t* data = nullptr;
    std::size_t length = 0;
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
    const std::string message = std::string("Rust UDP video ") + operation +
        " failed with status " + std::to_string(status);
    return Throw(env, message.c_str());
}

bool ReadUint8View(napi_env env, napi_value value, ByteView* output) {
    if (output == nullptr) return false;
    napi_typedarray_type type;
    std::size_t length = 0;
    void* data = nullptr;
    napi_value buffer = nullptr;
    std::size_t offset = 0;
    if (napi_get_typedarray_info(env, value, &type, &length, &data, &buffer, &offset) != napi_ok ||
        type != napi_uint8_array) return false;
    void* buffer_data = nullptr;
    std::size_t buffer_length = 0;
    if (napi_get_arraybuffer_info(env, buffer, &buffer_data, &buffer_length) != napi_ok ||
        offset > buffer_length || length > buffer_length - offset ||
        (length != 0 && (data == nullptr || buffer_data == nullptr ||
            static_cast<std::uint8_t*>(data) != static_cast<std::uint8_t*>(buffer_data) + offset))) {
        return false;
    }
    output->data = static_cast<const std::uint8_t*>(data);
    output->length = length;
    return true;
}

bool ReadUint32(napi_env env, napi_value value, std::uint32_t* output) {
    double raw = 0;
    if (output == nullptr || napi_get_value_double(env, value, &raw) != napi_ok ||
        !std::isfinite(raw) || std::floor(raw) != raw || raw < 0 ||
        raw > static_cast<double>(std::numeric_limits<std::uint32_t>::max())) return false;
    *output = static_cast<std::uint32_t>(raw);
    return true;
}

bool ReadSize(napi_env env, napi_value value, std::size_t* output) {
    constexpr double kMaxSafeInteger = 9007199254740991.0;
    double raw = 0;
    if (output == nullptr || napi_get_value_double(env, value, &raw) != napi_ok ||
        !std::isfinite(raw) || std::floor(raw) != raw || raw < 0 ||
        raw > kMaxSafeInteger) return false;
    *output = static_cast<std::size_t>(raw);
    return true;
}

bool ReadBool(napi_env env, napi_value value, bool* output) {
    return output != nullptr && napi_get_value_bool(env, value, output) == napi_ok;
}

bool CreateUint8Array(napi_env env, const std::uint8_t* bytes, std::size_t length,
                      napi_value* output) {
    if (output == nullptr || (length != 0 && bytes == nullptr)) return false;
    napi_value buffer = nullptr;
    void* destination = nullptr;
    if (napi_create_arraybuffer(env, length, &destination, &buffer) != napi_ok ||
        (length != 0 && destination == nullptr)) return false;
    if (length != 0) std::memcpy(destination, bytes, length);
    if (napi_create_typedarray(env, napi_uint8_array, length, buffer, 0, output) != napi_ok) {
        if (length != 0 && destination != nullptr) {
            auto* wiped = static_cast<volatile std::uint8_t*>(destination);
            for (std::size_t index = 0; index < length; ++index) wiped[index] = 0;
        }
        return false;
    }
    return true;
}

bool SetUint32(napi_env env, napi_value object, const char* name, std::uint32_t value) {
    napi_value property = nullptr;
    return napi_create_uint32(env, value, &property) == napi_ok &&
        napi_set_named_property(env, object, name, property) == napi_ok;
}

bool SetBool(napi_env env, napi_value object, const char* name, bool value) {
    napi_value property = nullptr;
    return napi_get_boolean(env, value, &property) == napi_ok &&
        napi_set_named_property(env, object, name, property) == napi_ok;
}

ReassemblerOwner* ReadOwner(napi_env env, napi_value value) {
    void* raw = nullptr;
    if (napi_get_value_external(env, value, &raw) != napi_ok || raw == nullptr) return nullptr;
    auto* owner = static_cast<ReassemblerOwner*>(raw);
    return owner->IsOpen() ? owner : nullptr;
}

void FinalizeOwner(napi_env /*env*/, void* data, void* /*hint*/) {
    delete static_cast<ReassemblerOwner*>(data);
}

napi_value FrameObject(napi_env env, const ScUdpVideoBytesViewV1& view) {
    if (view.struct_size != sizeof(view) || view.api_version != SC_API_VERSION_V1 ||
        view.reserved != 0) return Throw(env, "invalid Rust UDP video frame view");
    napi_value object = nullptr;
    napi_value frame = nullptr;
    if (napi_create_object(env, &object) != napi_ok ||
        !CreateUint8Array(env, view.data, view.length, &frame) ||
        napi_set_named_property(env, object, "frame", frame) != napi_ok) {
        return nullptr;
    }
    if (!SetBool(env, object, "isKeyframe", view.is_keyframe != 0)) return nullptr;
    return object;
}

napi_value DrainFrames(napi_env env, ReassemblerOwner* owner) {
    napi_value output = nullptr;
    if (napi_create_array_with_length(env, 0, &output) != napi_ok) return nullptr;
    std::size_t count = 0;
    for (;;) {
        ScUdpVideoBytesViewV1 view{};
        view.struct_size = sizeof(view);
        view.api_version = SC_API_VERSION_V1;
        const ScStatus status = owner->NextFrame(&view);
        if (status == SC_NO_FRAME) return output;
        if (status != SC_OK) return ThrowStatus(env, "reassembler next frame", status);
        napi_value item = FrameObject(env, view);
        if (item == nullptr || napi_set_element(env, output, count, item) != napi_ok) return nullptr;
        ++count;
    }
}

napi_value RuntimeAvailable(napi_env env, napi_callback_info info) {
    std::size_t argc = 0;
    if (napi_get_cb_info(env, info, &argc, nullptr, nullptr, nullptr) != napi_ok || argc != 0) {
        return Throw(env, "coreUdpVideoAvailable takes no arguments");
    }
    napi_value output = nullptr;
    return napi_get_boolean(env, ReassemblerOwner::RuntimeAvailable(), &output) == napi_ok
        ? output : nullptr;
}

napi_value Packetize(napi_env env, napi_callback_info info) {
    std::size_t argc = 6;
    napi_value args[6] = {nullptr, nullptr, nullptr, nullptr, nullptr, nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 6) {
        return Throw(env, "coreUdpVideoPacketize requires prefix, frame, sequence, epoch, keyframe and max payload");
    }
    ByteView prefix;
    ByteView frame;
    std::uint32_t frame_seq = 0;
    std::uint32_t gop_epoch = 0;
    bool is_keyframe = false;
    std::size_t max_payload = 0;
    if (!ReadUint8View(env, args[0], &prefix) || !ReadUint8View(env, args[1], &frame) ||
        !ReadUint32(env, args[2], &frame_seq) || !ReadUint32(env, args[3], &gop_epoch) ||
        !ReadBool(env, args[4], &is_keyframe) ||
        !ReadSize(env, args[5], &max_payload)) {
        return Throw(env, "invalid Rust UDP video packetize input");
    }
    ScUdpVideoPacketBatchV1* batch = nullptr;
    const ScStatus status = sc_udp_video_packetize_v1(
        prefix.data, prefix.length, frame.data, frame.length, frame_seq, gop_epoch,
        is_keyframe ? 1U : 0U, max_payload, &batch);
    if (status != SC_OK || batch == nullptr) {
        return status == SC_OK ? Throw(env, "Rust UDP video packetize returned no batch")
                               : ThrowStatus(env, "packetize", status);
    }
    napi_value output = nullptr;
    if (napi_create_array_with_length(env, sc_udp_video_packet_batch_count_v1(batch), &output) != napi_ok) {
        (void)sc_udp_video_packet_batch_free_v1(batch);
        return nullptr;
    }
    const std::size_t count = sc_udp_video_packet_batch_count_v1(batch);
    for (std::size_t index = 0; index < count; ++index) {
        ScUdpVideoBytesViewV1 view{};
        view.struct_size = sizeof(view);
        view.api_version = SC_API_VERSION_V1;
        const ScStatus get_status = sc_udp_video_packet_batch_get_v1(batch, index, &view);
        napi_value packet = nullptr;
        if (get_status == SC_OK &&
            (view.struct_size != sizeof(view) || view.api_version != SC_API_VERSION_V1 ||
             view.reserved != 0)) {
            (void)sc_udp_video_packet_batch_free_v1(batch);
            return Throw(env, "invalid Rust UDP video packet view");
        }
        if (get_status != SC_OK || !CreateUint8Array(env, view.data, view.length, &packet) ||
            napi_set_element(env, output, index, packet) != napi_ok) {
            (void)sc_udp_video_packet_batch_free_v1(batch);
            return get_status == SC_OK ? nullptr : ThrowStatus(env, "packet batch get", get_status);
        }
    }
    const ScStatus free_status = sc_udp_video_packet_batch_free_v1(batch);
    return free_status == SC_OK ? output : ThrowStatus(env, "packet batch free", free_status);
}

napi_value Parse(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Throw(env, "coreUdpVideoParse requires a Uint8Array");
    }
    ByteView input;
    if (!ReadUint8View(env, args[0], &input)) return Throw(env, "invalid Rust UDP video packet");
    ScUdpVideoPacketInfoV1 info_value{};
    info_value.struct_size = sizeof(info_value);
    info_value.api_version = SC_API_VERSION_V1;
    const ScStatus status = sc_udp_video_packet_parse_v1(input.data, input.length, &info_value);
    if (status == SC_INVALID_ARGUMENT || status == SC_UNSUPPORTED_VERSION ||
        status == SC_FRAME_TOO_LARGE) {
        napi_value null_value = nullptr;
        napi_get_null(env, &null_value);
        return null_value;
    }
    if (status != SC_OK) return ThrowStatus(env, "packet parse", status);
    if (info_value.struct_size != sizeof(info_value) ||
        info_value.api_version != SC_API_VERSION_V1) {
        return Throw(env, "invalid Rust UDP video packet info");
    }
    if (input.length < SC_UDP_VIDEO_HEADER_SIZE) return nullptr;
    napi_value output = nullptr;
    napi_value payload = nullptr;
    if (napi_create_object(env, &output) != napi_ok ||
        !SetBool(env, output, "isKeyframe", info_value.is_keyframe != 0) ||
        !SetUint32(env, output, "fragIndex", info_value.fragment_index) ||
        !SetUint32(env, output, "fragCount", info_value.fragment_count) ||
        !SetUint32(env, output, "frameSeq", info_value.frame_seq) ||
        !SetUint32(env, output, "gopEpoch", info_value.gop_epoch) ||
        !CreateUint8Array(env, input.data + SC_UDP_VIDEO_HEADER_SIZE,
                          input.length - SC_UDP_VIDEO_HEADER_SIZE, &payload) ||
        napi_set_named_property(env, output, "payload", payload) != napi_ok) {
        return nullptr;
    }
    return output;
}

napi_value ProbeEncode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    std::uint32_t token = 0;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadUint32(env, args[0], &token)) return Throw(env, "invalid UDP probe token");
    std::uint8_t bytes[SC_UDP_VIDEO_PROBE_SIZE] = {};
    std::size_t needed = 0;
    const ScStatus status = sc_udp_video_probe_encode_v1(
        token, bytes, sizeof(bytes), &needed);
    if (status != SC_OK || needed != sizeof(bytes)) {
        return status == SC_OK ? Throw(env, "Rust UDP probe size mismatch")
                               : ThrowStatus(env, "probe encode", status);
    }
    napi_value output = nullptr;
    return CreateUint8Array(env, bytes, needed, &output) ? output : nullptr;
}

napi_value ProbeDecode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ByteView bytes;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadUint8View(env, args[0], &bytes)) return Throw(env, "invalid UDP probe bytes");
    std::uint32_t token = 0;
    const ScStatus status = sc_udp_video_probe_decode_v1(bytes.data, bytes.length, &token);
    if (status == SC_INVALID_ARGUMENT || status == SC_UNSUPPORTED_VERSION ||
        status == SC_FRAME_TOO_LARGE) {
        napi_value null_value = nullptr;
        napi_get_null(env, &null_value);
        return null_value;
    }
    if (status != SC_OK) return ThrowStatus(env, "probe decode", status);
    napi_value output = nullptr;
    return napi_create_uint32(env, token, &output) == napi_ok ? output : nullptr;
}

napi_value ReassemblerNew(napi_env env, napi_callback_info info) {
    std::size_t argc = 0;
    if (napi_get_cb_info(env, info, &argc, nullptr, nullptr, nullptr) != napi_ok || argc != 0) {
        return Throw(env, "coreUdpVideoReassemblerNew takes no arguments");
    }
    auto* owner = new (std::nothrow) ReassemblerOwner();
    if (owner == nullptr || !owner->IsOpen()) {
        delete owner;
        return Throw(env, "Rust UDP video reassembler creation failed");
    }
    napi_value output = nullptr;
    if (napi_create_external(env, owner, FinalizeOwner, nullptr, &output) != napi_ok) {
        delete owner;
        return nullptr;
    }
    return output;
}

napi_value ReassemblerReset(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Throw(env, "coreUdpVideoReassemblerReset requires a handle");
    }
    ReassemblerOwner* owner = ReadOwner(env, args[0]);
    if (owner == nullptr) return Throw(env, "invalid Rust UDP video reassembler handle");
    const ScStatus status = owner->Reset();
    return status == SC_OK ? Undefined(env) : ThrowStatus(env, "reassembler reset", status);
}

napi_value ReassemblerPrepareEpoch(napi_env env, napi_callback_info info) {
    std::size_t argc = 4;
    napi_value args[4] = {nullptr, nullptr, nullptr, nullptr};
    std::uint32_t epoch = 0;
    std::uint32_t first_sequence = 0;
    bool has_first_sequence = false;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 4) {
        return Throw(env, "coreUdpVideoReassemblerPrepareEpoch requires four arguments");
    }
    ReassemblerOwner* owner = ReadOwner(env, args[0]);
    if (owner == nullptr || !ReadUint32(env, args[1], &epoch) ||
        !ReadBool(env, args[2], &has_first_sequence) ||
        !ReadUint32(env, args[3], &first_sequence)) {
        return Throw(env, "invalid Rust UDP video prepare epoch input");
    }
    const ScStatus status = owner->PrepareEpoch(epoch, has_first_sequence, first_sequence);
    return status == SC_OK ? Undefined(env) : ThrowStatus(env, "reassembler prepare epoch", status);
}

napi_value ReassemblerActivateEpoch(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Throw(env, "coreUdpVideoReassemblerActivateEpoch requires a handle");
    }
    ReassemblerOwner* owner = ReadOwner(env, args[0]);
    if (owner == nullptr) return Throw(env, "invalid Rust UDP video reassembler handle");
    std::uint32_t activated = 0;
    const ScStatus status = owner->ActivateEpoch(&activated);
    if (status != SC_OK) return ThrowStatus(env, "reassembler activate epoch", status);
    napi_value frames = DrainFrames(env, owner);
    napi_value output = nullptr;
    if (frames == nullptr || napi_create_object(env, &output) != napi_ok ||
        !SetBool(env, output, "activated", activated != 0) ||
        napi_set_named_property(env, output, "frames", frames) != napi_ok) return nullptr;
    return output;
}

napi_value ReassemblerIngest(napi_env env, napi_callback_info info) {
    std::size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    ByteView bytes;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 2) {
        return Throw(env, "coreUdpVideoReassemblerIngest requires handle and bytes");
    }
    ReassemblerOwner* owner = ReadOwner(env, args[0]);
    if (owner == nullptr || !ReadUint8View(env, args[1], &bytes)) {
        return Throw(env, "invalid Rust UDP video reassembler input");
    }
    std::uint32_t kind = SC_UDP_VIDEO_MALFORMED;
    const ScStatus status = owner->Ingest(bytes.data, bytes.length, &kind);
    if (status != SC_OK) return ThrowStatus(env, "reassembler ingest", status);
    if (kind > SC_UDP_VIDEO_MALFORMED) return Throw(env, "Rust UDP video returned invalid result kind");
    napi_value frames = DrainFrames(env, owner);
    napi_value output = nullptr;
    if (frames == nullptr || napi_create_object(env, &output) != napi_ok ||
        !SetUint32(env, output, "kind", kind) ||
        napi_set_named_property(env, output, "frames", frames) != napi_ok) return nullptr;
    return output;
}

napi_value ReassemblerState(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Throw(env, "coreUdpVideoReassemblerState requires a handle");
    }
    ReassemblerOwner* owner = ReadOwner(env, args[0]);
    if (owner == nullptr) return Throw(env, "invalid Rust UDP video reassembler handle");
    ScUdpVideoStateV1 state{};
    state.struct_size = sizeof(state);
    state.api_version = SC_API_VERSION_V1;
    const ScStatus status = owner->State(&state);
    if (status != SC_OK) return ThrowStatus(env, "reassembler state", status);
    if (state.struct_size != sizeof(state) || state.api_version != SC_API_VERSION_V1 ||
        state.reserved != 0) return Throw(env, "invalid Rust UDP video reassembler state");
    napi_value output = nullptr;
    if (napi_create_object(env, &output) != napi_ok ||
        !SetBool(env, output, "needsKeyframe", state.needs_keyframe != 0) ||
        !SetBool(env, output, "shouldRequestKeyframe", state.should_request_keyframe != 0) ||
        !SetBool(env, output, "hasPendingEpoch", state.has_pending_epoch != 0)) return nullptr;
    return output;
}

napi_value ReassemblerFree(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    void* raw = nullptr;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        napi_get_value_external(env, args[0], &raw) != napi_ok || raw == nullptr) {
        return Throw(env, "invalid Rust UDP video reassembler handle");
    }
    static_cast<ReassemblerOwner*>(raw)->Close();
    return Undefined(env);
}

} // namespace

void RegisterCoreUdpVideoNapi(napi_env env, napi_value exports) {
    napi_property_descriptor descriptors[] = {
        {"coreUdpVideoAvailable", nullptr, RuntimeAvailable, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreUdpVideoPacketize", nullptr, Packetize, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreUdpVideoParse", nullptr, Parse, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreUdpVideoProbeEncode", nullptr, ProbeEncode, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreUdpVideoProbeDecode", nullptr, ProbeDecode, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreUdpVideoReassemblerNew", nullptr, ReassemblerNew, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreUdpVideoReassemblerReset", nullptr, ReassemblerReset, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreUdpVideoReassemblerPrepareEpoch", nullptr, ReassemblerPrepareEpoch, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreUdpVideoReassemblerActivateEpoch", nullptr, ReassemblerActivateEpoch, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreUdpVideoReassemblerIngest", nullptr, ReassemblerIngest, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreUdpVideoReassemblerState", nullptr, ReassemblerState, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreUdpVideoReassemblerFree", nullptr, ReassemblerFree, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    if (napi_define_properties(env, exports,
                               sizeof(descriptors) / sizeof(descriptors[0]), descriptors) != napi_ok) {
        napi_throw_error(env, nullptr, "failed to register Rust UDP video NAPI");
    }
}
