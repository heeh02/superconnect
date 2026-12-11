#include "CoreCapabilityNapi.h"

#include "CoreCapabilityActiveBridge.h"

#include <array>
#include <cstdint>
#include <cstring>
#include <new>
#include <vector>

namespace {

using superconnect::capability::CapabilityOwner;

napi_value Throw(napi_env env, const char* message) {
    napi_throw_error(env, nullptr, message);
    return nullptr;
}

template<typename Value>
bool ReadExactBytes(napi_env env, napi_value input, Value* output) {
    if (output == nullptr) return false;
    napi_typedarray_type type;
    std::size_t length = 0;
    void* data = nullptr;
    napi_value buffer = nullptr;
    std::size_t offset = 0;
    if (napi_get_typedarray_info(env, input, &type, &length, &data, &buffer, &offset) != napi_ok ||
        type != napi_uint8_array || length != sizeof(Value) || data == nullptr) {
        return false;
    }
    void* buffer_data = nullptr;
    std::size_t buffer_length = 0;
    if (napi_get_arraybuffer_info(env, buffer, &buffer_data, &buffer_length) != napi_ok ||
        buffer_data == nullptr || offset > buffer_length || sizeof(Value) > buffer_length - offset ||
        static_cast<std::uint8_t*>(data) != static_cast<std::uint8_t*>(buffer_data) + offset) {
        return false;
    }
    std::memcpy(output, data, sizeof(Value));
    return true;
}

napi_value CreateBytes(napi_env env, const void* bytes, std::size_t length) {
    napi_value buffer = nullptr;
    void* destination = nullptr;
    napi_value output = nullptr;
    if ((bytes == nullptr && length != 0) ||
        napi_create_arraybuffer(env, length, &destination, &buffer) != napi_ok ||
        (length != 0 && destination == nullptr)) {
        return nullptr;
    }
    if (length != 0) std::memcpy(destination, bytes, length);
    return napi_create_typedarray(env, napi_uint8_array, length, buffer, 0, &output) == napi_ok
        ? output : nullptr;
}

bool ReadBytes(napi_env env, napi_value input, const std::uint8_t** bytes, std::size_t* length) {
    if (bytes == nullptr || length == nullptr) return false;
    napi_typedarray_type type;
    void* data = nullptr;
    napi_value buffer = nullptr;
    std::size_t offset = 0;
    if (napi_get_typedarray_info(env, input, &type, length, &data, &buffer, &offset) != napi_ok ||
        type != napi_uint8_array || (data == nullptr && *length != 0)) return false;
    void* buffer_data = nullptr;
    std::size_t buffer_length = 0;
    if (napi_get_arraybuffer_info(env, buffer, &buffer_data, &buffer_length) != napi_ok ||
        (buffer_data == nullptr && buffer_length != 0) || offset > buffer_length ||
        *length > buffer_length - offset ||
        (*length != 0 && static_cast<std::uint8_t*>(data) !=
            static_cast<std::uint8_t*>(buffer_data) + offset)) return false;
    *bytes = static_cast<const std::uint8_t*>(data);
    return true;
}

napi_value Null(napi_env env) {
    napi_value output = nullptr;
    return napi_get_null(env, &output) == napi_ok ? output : nullptr;
}

CapabilityOwner* ReadOwner(napi_env env, napi_value value) {
    void* raw = nullptr;
    if (napi_get_value_external(env, value, &raw) != napi_ok || raw == nullptr) return nullptr;
    auto* owner = static_cast<CapabilityOwner*>(raw);
    return owner->IsOpen() ? owner : nullptr;
}

void FinalizeOwner(napi_env /*env*/, void* data, void* /*hint*/) {
    delete static_cast<CapabilityOwner*>(data);
}

napi_value CoreCapabilityAbiVersion(napi_env env, napi_callback_info info) {
    std::size_t argc = 0;
    if (napi_get_cb_info(env, info, &argc, nullptr, nullptr, nullptr) != napi_ok || argc != 0) {
        return Throw(env, "coreCapabilityAbiVersion takes no arguments");
    }
    napi_value output = nullptr;
    return napi_create_uint32(env, sc_harmony_capability_active_marker_v1(), &output) == napi_ok
        ? output : nullptr;
}

napi_value CoreCapabilityNew(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScCapabilityConfigV1 config{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadExactBytes(env, args[0], &config)) {
        return Throw(env, "invalid Rust capability configuration");
    }
    auto* owner = new (std::nothrow) CapabilityOwner(config);
    if (owner == nullptr || !owner->IsOpen()) {
        delete owner;
        return Throw(env, "Rust capability creation failed");
    }
    napi_value output = nullptr;
    if (napi_create_external(env, owner, FinalizeOwner, nullptr, &output) != napi_ok) {
        delete owner;
        return nullptr;
    }
    return output;
}

napi_value CoreCapabilityApply(napi_env env, napi_callback_info info) {
    std::size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    ScCapabilityEventV1 event{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 2) {
        return Throw(env, "coreCapabilityApply requires handle and event");
    }
    CapabilityOwner* owner = ReadOwner(env, args[0]);
    if (owner == nullptr || !ReadExactBytes(env, args[1], &event)) {
        return Throw(env, "invalid Rust capability event");
    }
    std::array<ScCapabilityEffectV1, SC_CAPABILITY_MAX_EFFECTS_V1> effects{};
    std::size_t count = 0;
    if (owner->Apply(event, effects.data(), effects.size(), &count) != SC_OK ||
        count > effects.size()) {
        return Throw(env, "Rust capability apply failed");
    }
    return CreateBytes(env, effects.data(), count * sizeof(ScCapabilityEffectV1));
}

napi_value CoreCapabilitySnapshot(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Throw(env, "coreCapabilitySnapshot requires handle");
    }
    CapabilityOwner* owner = ReadOwner(env, args[0]);
    if (owner == nullptr) return Throw(env, "invalid Rust capability handle");
    const ScCapabilitySnapshotV1 snapshot = owner->Snapshot();
    if (snapshot.struct_size != sizeof(snapshot) || snapshot.api_version != SC_API_VERSION_V1) {
        return Throw(env, "Rust capability snapshot failed");
    }
    return CreateBytes(env, &snapshot, sizeof(snapshot));
}

napi_value CoreCapabilityFree(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    void* raw = nullptr;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        napi_get_value_external(env, args[0], &raw) != napi_ok || raw == nullptr) {
        return Throw(env, "invalid Rust capability handle");
    }
    (void)static_cast<CapabilityOwner*>(raw)->Close();
    napi_value output = nullptr;
    napi_get_undefined(env, &output);
    return output;
}

napi_value CoreCapabilityWireEncode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScCapabilityEventV1 event{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadExactBytes(env, args[0], &event)) return Null(env);
    std::size_t needed = 0;
    if (sc_capability_wire_encode_v1(&event, nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL ||
        needed == 0 || needed > 1024) return Null(env);
    std::vector<std::uint8_t> output(needed);
    std::size_t written = needed;
    if (sc_capability_wire_encode_v1(&event, output.data(), output.size(), &written) != SC_OK ||
        written != output.size()) return Null(env);
    return CreateBytes(env, output.data(), output.size());
}

napi_value CoreCapabilityWireDecode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    const std::uint8_t* bytes = nullptr;
    std::size_t length = 0;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadBytes(env, args[0], &bytes, &length)) return Null(env);
    ScCapabilityEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    if (sc_capability_wire_decode_v1(bytes, length, &event) != SC_OK) return Null(env);
    return CreateBytes(env, &event, sizeof(event));
}

} // namespace

void RegisterCoreCapabilityNapi(napi_env env, napi_value exports) {
    napi_property_descriptor descriptors[] = {
        {"coreCapabilityAbiVersion", nullptr, CoreCapabilityAbiVersion, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreCapabilityNew", nullptr, CoreCapabilityNew, nullptr, nullptr, nullptr, napi_default,
         nullptr},
        {"coreCapabilityApply", nullptr, CoreCapabilityApply, nullptr, nullptr, nullptr, napi_default,
         nullptr},
        {"coreCapabilitySnapshot", nullptr, CoreCapabilitySnapshot, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreCapabilityFree", nullptr, CoreCapabilityFree, nullptr, nullptr, nullptr, napi_default,
         nullptr},
        {"coreCapabilityWireEncode", nullptr, CoreCapabilityWireEncode, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreCapabilityWireDecode", nullptr, CoreCapabilityWireDecode, nullptr, nullptr, nullptr,
         napi_default, nullptr},
    };
    if (napi_define_properties(env, exports, sizeof(descriptors) / sizeof(descriptors[0]),
                               descriptors) != napi_ok) {
        napi_throw_error(env, nullptr, "failed to register Rust capability NAPI");
    }
}
