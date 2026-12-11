#include "CoreReceiverProgressNapi.h"

#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <new>

#include "CoreReceiverProgressActiveBridge.h"
#include "superconnect_media_recovery.h"

namespace {

constexpr double kMaxExactInteger = 9007199254740991.0;
constexpr std::size_t kProgressWireMaxBytes = 1024;
constexpr std::size_t kRecoveryWireMaxBytes = 512;
constexpr std::size_t kKeyframeWireMaxBytes = 256;
constexpr std::size_t kVideoConfigWireMaxBytes = 256;

struct StagePayload {
    std::uint32_t stage;
    std::uint64_t sessionGeneration;
    std::uint64_t sourceFrameId;
};

struct StageBridge {
    std::mutex mutex;
    napi_threadsafe_function tsfn = nullptr;
};

StageBridge g_stageBridge;

void ReceiverStageTrampoline(std::uint32_t stage, std::uint64_t generation,
                             std::uint64_t sourceFrameId, void* context) {
    auto* bridge = static_cast<StageBridge*>(context);
    if (bridge == nullptr) return;
    std::lock_guard<std::mutex> lock(bridge->mutex);
    if (bridge->tsfn == nullptr) return;
    auto* payload = new (std::nothrow) StagePayload{stage, generation, sourceFrameId};
    if (payload == nullptr) return;
    if (napi_call_threadsafe_function(bridge->tsfn, payload, napi_tsfn_nonblocking) != napi_ok) {
        delete payload;
    }
}

void ReceiverStageCallJs(napi_env env, napi_value callback, void*, void* data) {
    auto* payload = static_cast<StagePayload*>(data);
    if (payload != nullptr && env != nullptr && callback != nullptr) {
        napi_value event = nullptr;
        napi_create_object(env, &event);
        napi_value value = nullptr;
        napi_create_uint32(env, payload->stage, &value);
        napi_set_named_property(env, event, "stage", value);
        napi_create_double(env, static_cast<double>(payload->sessionGeneration), &value);
        napi_set_named_property(env, event, "sessionGeneration", value);
        napi_create_double(env, static_cast<double>(payload->sourceFrameId), &value);
        napi_set_named_property(env, event, "sourceFrameId", value);
        napi_value undefined = nullptr;
        napi_get_undefined(env, &undefined);
        napi_call_function(env, undefined, callback, 1, &event, nullptr);
    }
    delete payload;
}

void ClearStageCallback() {
    superconnect::receiver_progress::SharedReceiverProgressOwner().SetStageCallback(nullptr, nullptr);
    napi_threadsafe_function old = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_stageBridge.mutex);
        old = g_stageBridge.tsfn;
        g_stageBridge.tsfn = nullptr;
    }
    if (old != nullptr) napi_release_threadsafe_function(old, napi_tsfn_release);
}

napi_value Throw(napi_env env, const char* message) {
    napi_throw_error(env, nullptr, message);
    return nullptr;
}

napi_value Null(napi_env env) {
    napi_value output = nullptr;
    return napi_get_null(env, &output) == napi_ok ? output : nullptr;
}

bool ReadExactBytes(napi_env env, napi_value value, void* output, std::size_t expected) {
    napi_typedarray_type type;
    std::size_t length = 0;
    void* data = nullptr;
    napi_value buffer = nullptr;
    std::size_t offset = 0;
    if (value == nullptr || output == nullptr
        || napi_get_typedarray_info(env, value, &type, &length, &data, &buffer, &offset) != napi_ok
        || type != napi_uint8_array || length != expected || data == nullptr) {
        return false;
    }
    std::memcpy(output, data, expected);
    return true;
}

bool ReadBoundedBytes(napi_env env, napi_value value, const std::uint8_t** output,
                      std::size_t* length) {
    if (output == nullptr || length == nullptr || value == nullptr) return false;
    napi_typedarray_type type;
    void* data = nullptr;
    napi_value buffer = nullptr;
    std::size_t offset = 0;
    if (napi_get_typedarray_info(env, value, &type, length, &data, &buffer, &offset) != napi_ok ||
        type != napi_uint8_array || *length > kProgressWireMaxBytes ||
        (*length != 0 && data == nullptr)) return false;
    void* bufferData = nullptr;
    std::size_t bufferLength = 0;
    if (napi_get_arraybuffer_info(env, buffer, &bufferData, &bufferLength) != napi_ok ||
        offset > bufferLength || *length > bufferLength - offset ||
        (*length != 0 && static_cast<std::uint8_t*>(data) !=
            static_cast<std::uint8_t*>(bufferData) + offset)) return false;
    *output = *length == 0 ? nullptr : static_cast<const std::uint8_t*>(data);
    return true;
}

napi_value CreateBytes(napi_env env, const void* bytes, std::size_t length) {
    void* destination = nullptr;
    napi_value arrayBuffer = nullptr;
    napi_value view = nullptr;
    if (napi_create_arraybuffer(env, length, &destination, &arrayBuffer) != napi_ok
        || destination == nullptr) {
        return nullptr;
    }
    std::memcpy(destination, bytes, length);
    return napi_create_typedarray(env, napi_uint8_array, length, arrayBuffer, 0, &view) == napi_ok
        ? view : nullptr;
}

bool ReadExactU64(napi_env env, napi_value value, std::uint64_t* output) {
    double raw = 0;
    if (output == nullptr || value == nullptr || napi_get_value_double(env, value, &raw) != napi_ok
        || !std::isfinite(raw) || std::floor(raw) != raw || raw < 1.0 || raw > kMaxExactInteger) {
        return false;
    }
    *output = static_cast<std::uint64_t>(raw);
    return true;
}

napi_value CoreReceiverProgressAbiVersion(napi_env env, napi_callback_info) {
    napi_value output = nullptr;
    return napi_create_uint32(env, sc_harmony_receiver_progress_active_marker_v1(), &output) == napi_ok
        ? output : nullptr;
}

napi_value CoreReceiverProgressNowUs(napi_env env, napi_callback_info) {
    napi_value output = nullptr;
    const double now = static_cast<double>(superconnect::receiver_progress::MonotonicNowUs());
    return napi_create_double(env, now, &output) == napi_ok ? output : nullptr;
}

napi_value CoreReceiverProgressBegin(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    ScReceiverProgressConfigV1 config{};
    if (argc != 1 || !ReadExactBytes(env, args[0], &config, sizeof(config))) {
        return Throw(env, "coreReceiverProgressBegin requires one exact config record");
    }
    if (superconnect::receiver_progress::SharedReceiverProgressOwner().Begin(config) != SC_OK) {
        return Throw(env, "coreReceiverProgressBegin rejected config");
    }
    napi_value output = nullptr;
    napi_get_undefined(env, &output);
    return output;
}

napi_value CoreReceiverProgressApply(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    ScReceiverProgressEventV1 event{};
    if (argc != 1 || !ReadExactBytes(env, args[0], &event, sizeof(event))) {
        return Throw(env, "coreReceiverProgressApply requires one exact event record");
    }
    // Decoder stages are native callback facts. Presented has no producer until an actual
    // DisplaySync/Surface callback exists, so ArkTS cannot manufacture either category.
    if (event.type != SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE
        && event.type != SC_RECEIVER_PROGRESS_EVENT_AWAITING_ANCHOR
        && event.type != SC_RECEIVER_PROGRESS_EVENT_RECOVERY_STARTED
        && event.type != SC_RECEIVER_PROGRESS_EVENT_FATAL
        && event.type != SC_RECEIVER_PROGRESS_EVENT_RESET) {
        return Throw(env, "coreReceiverProgressApply event is not ArkTS-owned");
    }
    ScReceiverProgressEffectV1 effect{};
    effect.struct_size = sizeof(effect);
    effect.api_version = SC_API_VERSION_V1;
    if (superconnect::receiver_progress::SharedReceiverProgressOwner().Apply(event, &effect) != SC_OK) {
        return Throw(env, "coreReceiverProgressApply rejected event");
    }
    return CreateBytes(env, &effect, sizeof(effect));
}

napi_value CoreReceiverProgressSnapshot(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::uint64_t observedAtUs = 0;
    if (argc != 1 || !ReadExactU64(env, args[0], &observedAtUs)) {
        return Throw(env, "coreReceiverProgressSnapshot requires an exact monotonic timestamp");
    }
    ScReceiverProgressSnapshotV1 snapshot{};
    snapshot.struct_size = sizeof(snapshot);
    snapshot.api_version = SC_API_VERSION_V1;
    if (superconnect::receiver_progress::SharedReceiverProgressOwner().Snapshot(
            observedAtUs, &snapshot) != SC_OK) {
        return Throw(env, "coreReceiverProgressSnapshot unavailable");
    }
    return CreateBytes(env, &snapshot, sizeof(snapshot));
}

napi_value CoreReceiverProgressWireEncode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScReceiverProgressWireV1 record{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadExactBytes(env, args[0], &record, sizeof(record))) return Null(env);
    std::size_t needed = 0;
    ScStatus status = sc_receiver_progress_wire_encode_v1(&record, nullptr, 0, &needed);
    if (status == SC_INVALID_ARGUMENT || status == SC_UNSUPPORTED_VERSION) return Null(env);
    if (status != SC_BUFFER_TOO_SMALL || needed == 0 || needed > kProgressWireMaxBytes) {
        return Throw(env, "Rust receiver progress wire sizing failed");
    }
    const std::size_t expected = needed;
    std::array<std::uint8_t, kProgressWireMaxBytes> output{};
    status = sc_receiver_progress_wire_encode_v1(&record, output.data(), expected, &needed);
    if (status != SC_OK || needed != expected) {
        return Throw(env, "Rust receiver progress wire encoding failed");
    }
    return CreateBytes(env, output.data(), expected);
}

napi_value CoreReceiverProgressWireDecode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Null(env);
    }
    const std::uint8_t* bytes = nullptr;
    std::size_t length = 0;
    if (!ReadBoundedBytes(env, args[0], &bytes, &length)) return Null(env);
    ScReceiverProgressWireV1 record{};
    record.struct_size = sizeof(record);
    record.api_version = SC_API_VERSION_V1;
    const ScStatus status = sc_receiver_progress_wire_decode_v1(bytes, length, &record);
    if (status == SC_INVALID_ARGUMENT) return Null(env);
    if (status != SC_OK) return Throw(env, "Rust receiver progress wire decoding failed");
    return CreateBytes(env, &record, sizeof(record));
}

napi_value CoreMediaRecoveryWireEncode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScMediaRecoveryWireV1 record{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadExactBytes(env, args[0], &record, sizeof(record))) return Null(env);
    std::size_t needed = 0;
    ScStatus status = sc_media_recovery_wire_encode_v1(&record, nullptr, 0, &needed);
    if (status == SC_INVALID_ARGUMENT || status == SC_UNSUPPORTED_VERSION) return Null(env);
    if (status != SC_BUFFER_TOO_SMALL || needed == 0 || needed > kRecoveryWireMaxBytes) {
        return Throw(env, "Rust media recovery wire sizing failed");
    }
    const std::size_t expected = needed;
    std::array<std::uint8_t, kRecoveryWireMaxBytes> output{};
    status = sc_media_recovery_wire_encode_v1(&record, output.data(), expected, &needed);
    if (status != SC_OK || needed != expected) {
        return Throw(env, "Rust media recovery wire encoding failed");
    }
    return CreateBytes(env, output.data(), expected);
}

napi_value CoreMediaRecoveryWireDecode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Null(env);
    }
    const std::uint8_t* bytes = nullptr;
    std::size_t length = 0;
    if (!ReadBoundedBytes(env, args[0], &bytes, &length) || length > kRecoveryWireMaxBytes) {
        return Null(env);
    }
    ScMediaRecoveryWireV1 record{};
    record.struct_size = sizeof(record);
    record.api_version = SC_API_VERSION_V1;
    const ScStatus status = sc_media_recovery_wire_decode_v1(bytes, length, &record);
    if (status == SC_INVALID_ARGUMENT) return Null(env);
    if (status != SC_OK) return Throw(env, "Rust media recovery wire decoding failed");
    return CreateBytes(env, &record, sizeof(record));
}

napi_value CoreKeyframeRequestWireEncode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScKeyframeRequestWireV1 record{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadExactBytes(env, args[0], &record, sizeof(record))) return Null(env);
    std::size_t needed = 0;
    ScStatus status = sc_keyframe_request_wire_encode_v1(&record, nullptr, 0, &needed);
    if (status == SC_INVALID_ARGUMENT || status == SC_UNSUPPORTED_VERSION) return Null(env);
    if (status != SC_BUFFER_TOO_SMALL || needed == 0 || needed > kKeyframeWireMaxBytes) {
        return Throw(env, "Rust keyframe request wire sizing failed");
    }
    const std::size_t expected = needed;
    std::array<std::uint8_t, kKeyframeWireMaxBytes> output{};
    status = sc_keyframe_request_wire_encode_v1(&record, output.data(), expected, &needed);
    if (status != SC_OK || needed != expected) {
        return Throw(env, "Rust keyframe request wire encoding failed");
    }
    return CreateBytes(env, output.data(), expected);
}

napi_value CoreKeyframeRequestWireDecode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Null(env);
    }
    const std::uint8_t* bytes = nullptr;
    std::size_t length = 0;
    if (!ReadBoundedBytes(env, args[0], &bytes, &length) || length > kKeyframeWireMaxBytes) {
        return Null(env);
    }
    ScKeyframeRequestWireV1 record{};
    record.struct_size = sizeof(record);
    record.api_version = SC_API_VERSION_V1;
    const ScStatus status = sc_keyframe_request_wire_decode_v1(bytes, length, &record);
    if (status == SC_INVALID_ARGUMENT) return Null(env);
    if (status != SC_OK) return Throw(env, "Rust keyframe request wire decoding failed");
    return CreateBytes(env, &record, sizeof(record));
}

napi_value CoreVideoConfigWireEncode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScVideoConfigWireV1 record{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadExactBytes(env, args[0], &record, sizeof(record))) return Null(env);
    std::size_t needed = 0;
    ScStatus status = sc_video_config_wire_encode_v1(&record, nullptr, 0, &needed);
    if (status == SC_INVALID_ARGUMENT || status == SC_UNSUPPORTED_VERSION) return Null(env);
    if (status != SC_BUFFER_TOO_SMALL || needed == 0 || needed > kVideoConfigWireMaxBytes) {
        return Throw(env, "Rust video config wire sizing failed");
    }
    const std::size_t expected = needed;
    std::array<std::uint8_t, kVideoConfigWireMaxBytes> output{};
    status = sc_video_config_wire_encode_v1(&record, output.data(), expected, &needed);
    if (status != SC_OK || needed != expected) {
        return Throw(env, "Rust video config wire encoding failed");
    }
    return CreateBytes(env, output.data(), expected);
}

napi_value CoreVideoConfigWireDecode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Null(env);
    }
    const std::uint8_t* bytes = nullptr;
    std::size_t length = 0;
    if (!ReadBoundedBytes(env, args[0], &bytes, &length) || length > kVideoConfigWireMaxBytes) {
        return Null(env);
    }
    ScVideoConfigWireV1 record{};
    record.struct_size = sizeof(record);
    record.api_version = SC_API_VERSION_V1;
    const ScStatus status = sc_video_config_wire_decode_v1(bytes, length, &record);
    if (status == SC_INVALID_ARGUMENT) return Null(env);
    if (status != SC_OK) return Throw(env, "Rust video config wire decoding failed");
    return CreateBytes(env, &record, sizeof(record));
}

napi_value CoreReceiverProgressClose(napi_env env, napi_callback_info) {
    if (superconnect::receiver_progress::SharedReceiverProgressOwner().Close() != SC_OK) {
        return Throw(env, "coreReceiverProgressClose failed");
    }
    napi_value output = nullptr;
    napi_get_undefined(env, &output);
    return output;
}

napi_value CoreReceiverProgressWatchFrame(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::uint64_t sourceFrameId = 0;
    if (argc != 1 || !ReadExactU64(env, args[0], &sourceFrameId)
        || superconnect::receiver_progress::SharedReceiverProgressOwner().WatchFrame(sourceFrameId)
            != SC_OK) {
        return Throw(env, "coreReceiverProgressWatchFrame rejected frame identity");
    }
    napi_value output = nullptr;
    napi_get_undefined(env, &output);
    return output;
}

napi_value SetReceiverProgressStageCallback(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    ClearStageCallback();
    napi_valuetype type = napi_undefined;
    if (argc != 1 || args[0] == nullptr || napi_typeof(env, args[0], &type) != napi_ok
        || type != napi_function) {
        napi_value output = nullptr;
        napi_get_undefined(env, &output);
        return output;
    }
    napi_value name = nullptr;
    napi_create_string_utf8(env, "scReceiverProgressStage", NAPI_AUTO_LENGTH, &name);
    napi_threadsafe_function next = nullptr;
    if (napi_create_threadsafe_function(env, args[0], nullptr, name, 8, 1, nullptr, nullptr,
                                        nullptr, ReceiverStageCallJs, &next) != napi_ok) {
        return Throw(env, "receiver progress stage callback creation failed");
    }
    {
        std::lock_guard<std::mutex> lock(g_stageBridge.mutex);
        g_stageBridge.tsfn = next;
    }
    superconnect::receiver_progress::SharedReceiverProgressOwner().SetStageCallback(
        ReceiverStageTrampoline, &g_stageBridge);
    napi_value output = nullptr;
    napi_get_undefined(env, &output);
    return output;
}

}  // namespace

void RegisterCoreReceiverProgressNapi(napi_env env, napi_value exports) {
    napi_property_descriptor descriptors[] = {
        {"coreReceiverProgressAbiVersion", nullptr, CoreReceiverProgressAbiVersion,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreReceiverProgressNowUs", nullptr, CoreReceiverProgressNowUs,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreReceiverProgressBegin", nullptr, CoreReceiverProgressBegin,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreReceiverProgressApply", nullptr, CoreReceiverProgressApply,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreReceiverProgressSnapshot", nullptr, CoreReceiverProgressSnapshot,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreReceiverProgressWireEncode", nullptr, CoreReceiverProgressWireEncode,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreReceiverProgressWireDecode", nullptr, CoreReceiverProgressWireDecode,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreMediaRecoveryWireEncode", nullptr, CoreMediaRecoveryWireEncode,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreMediaRecoveryWireDecode", nullptr, CoreMediaRecoveryWireDecode,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreKeyframeRequestWireEncode", nullptr, CoreKeyframeRequestWireEncode,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreKeyframeRequestWireDecode", nullptr, CoreKeyframeRequestWireDecode,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreVideoConfigWireEncode", nullptr, CoreVideoConfigWireEncode,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreVideoConfigWireDecode", nullptr, CoreVideoConfigWireDecode,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreReceiverProgressClose", nullptr, CoreReceiverProgressClose,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreReceiverProgressWatchFrame", nullptr, CoreReceiverProgressWatchFrame,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setReceiverProgressStageCallback", nullptr, SetReceiverProgressStageCallback,
         nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(descriptors) / sizeof(descriptors[0]), descriptors);
}
