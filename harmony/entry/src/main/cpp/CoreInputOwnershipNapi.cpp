#include "CoreInputOwnershipNapi.h"

#include "CoreInputOwnershipActiveBridge.h"
#include "superconnect_session.h"

#include <array>
#include <cstdint>
#include <cstring>
#include <new>

namespace {

using superconnect::input_ownership::InputOwnershipOwner;

napi_value Throw(napi_env env, const char* message) {
    napi_throw_error(env, nullptr, message);
    return nullptr;
}

napi_value Null(napi_env env) {
    napi_value output = nullptr;
    return napi_get_null(env, &output) == napi_ok ? output : nullptr;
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
        static_cast<uint8_t*>(data) != static_cast<uint8_t*>(buffer_data) + offset) {
        return false;
    }
    std::memcpy(output, data, sizeof(Value));
    return true;
}

bool ReadBoundedBytes(napi_env env, napi_value input, const std::uint8_t** output,
                      std::size_t* length) {
    napi_typedarray_type type;
    void* data = nullptr;
    napi_value buffer = nullptr;
    std::size_t offset = 0;
    if (output == nullptr || length == nullptr || input == nullptr ||
        napi_get_typedarray_info(env, input, &type, length, &data, &buffer, &offset) != napi_ok ||
        type != napi_uint8_array || *length > 160 || (*length != 0 && data == nullptr)) return false;
    void* base = nullptr;
    std::size_t capacity = 0;
    if (napi_get_arraybuffer_info(env, buffer, &base, &capacity) != napi_ok || offset > capacity ||
        *length > capacity - offset || (*length != 0 && static_cast<std::uint8_t*>(data) !=
            static_cast<std::uint8_t*>(base) + offset)) return false;
    *output = *length == 0 ? nullptr : static_cast<const std::uint8_t*>(data);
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

InputOwnershipOwner* ReadOwner(napi_env env, napi_value value) {
    void* raw = nullptr;
    if (napi_get_value_external(env, value, &raw) != napi_ok || raw == nullptr) return nullptr;
    auto* owner = static_cast<InputOwnershipOwner*>(raw);
    return owner->IsOpen() ? owner : nullptr;
}

void FinalizeOwner(napi_env /*env*/, void* data, void* /*hint*/) {
    delete static_cast<InputOwnershipOwner*>(data);
}

napi_value CoreInputOwnershipAbiVersion(napi_env env, napi_callback_info info) {
    std::size_t argc = 0;
    if (napi_get_cb_info(env, info, &argc, nullptr, nullptr, nullptr) != napi_ok || argc != 0) {
        return Throw(env, "coreInputOwnershipAbiVersion takes no arguments");
    }
    napi_value output = nullptr;
    return napi_create_uint32(env, sc_harmony_input_ownership_active_marker_v1(), &output) == napi_ok
        ? output : nullptr;
}

napi_value CoreInputOwnershipNew(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScInputOwnershipConfigV1 config{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadExactBytes(env, args[0], &config)) {
        return Throw(env, "invalid Rust input ownership configuration");
    }
    auto* owner = new (std::nothrow) InputOwnershipOwner(config);
    if (owner == nullptr || !owner->IsOpen()) {
        delete owner;
        return Throw(env, "Rust input ownership creation failed");
    }
    napi_value output = nullptr;
    if (napi_create_external(env, owner, FinalizeOwner, nullptr, &output) != napi_ok) {
        delete owner;
        return nullptr;
    }
    return output;
}

napi_value CoreInputOwnershipApply(napi_env env, napi_callback_info info) {
    std::size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    ScInputOwnershipEventV1 event{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 2) {
        return Throw(env, "coreInputOwnershipApply requires handle and event");
    }
    InputOwnershipOwner* owner = ReadOwner(env, args[0]);
    if (owner == nullptr || !ReadExactBytes(env, args[1], &event)) {
        return Throw(env, "invalid Rust input ownership event");
    }
    std::array<ScInputOwnershipEffectV1, SC_INPUT_OWNERSHIP_MAX_EFFECTS> effects{};
    uint32_t count = 0;
    if (owner->Apply(event, effects.data(), effects.size(), &count) != SC_OK ||
        count > effects.size()) {
        return Throw(env, "Rust input ownership apply failed");
    }
    return CreateBytes(env, effects.data(), count * sizeof(ScInputOwnershipEffectV1));
}

napi_value CoreInputOwnershipSnapshot(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Throw(env, "coreInputOwnershipSnapshot requires handle");
    }
    InputOwnershipOwner* owner = ReadOwner(env, args[0]);
    if (owner == nullptr) return Throw(env, "invalid Rust input ownership handle");
    const ScInputOwnershipSnapshotV1 snapshot = owner->Snapshot();
    if (snapshot.struct_size != sizeof(snapshot) || snapshot.api_version != SC_API_VERSION_V1) {
        return Throw(env, "Rust input ownership snapshot failed");
    }
    return CreateBytes(env, &snapshot, sizeof(snapshot));
}

napi_value CoreInputResetWireEncode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScInputResetWireV1 value{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadExactBytes(env, args[0], &value)) return Throw(env, "invalid input reset record");
    std::size_t needed = 0;
    if (sc_input_reset_wire_encode_v1(&value, nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL ||
        needed == 0 || needed > 160) return Null(env);
    std::array<std::uint8_t, 160> output{};
    const std::size_t capacity = needed;
    if (sc_input_reset_wire_encode_v1(&value, output.data(), capacity, &needed) != SC_OK ||
        needed != capacity) return Null(env);
    return CreateBytes(env, output.data(), needed);
}

napi_value CoreInputResetWireDecode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    const std::uint8_t* input = nullptr;
    std::size_t length = 0;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadBoundedBytes(env, args[0], &input, &length)) return Null(env);
    ScInputResetWireV1 output{};
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    return sc_input_reset_wire_decode_v1(input, length, &output) == SC_OK
        ? CreateBytes(env, &output, sizeof(output)) : Null(env);
}

napi_value CoreSessionControlWireEncode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScSessionControlWireV1 value{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadExactBytes(env, args[0], &value)) return Throw(env, "invalid session control record");
    std::size_t needed = 0;
    if (sc_session_control_wire_encode_v1(&value, nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL ||
        needed == 0 || needed > 160) return Null(env);
    std::array<std::uint8_t, 160> output{};
    const std::size_t capacity = needed;
    if (sc_session_control_wire_encode_v1(&value, output.data(), capacity, &needed) != SC_OK ||
        needed != capacity) return Null(env);
    return CreateBytes(env, output.data(), needed);
}

napi_value CoreSessionControlWireDecode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    const std::uint8_t* input = nullptr;
    std::size_t length = 0;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadBoundedBytes(env, args[0], &input, &length)) return Null(env);
    ScSessionControlWireV1 output{};
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    return sc_session_control_wire_decode_v1(input, length, &output) == SC_OK
        ? CreateBytes(env, &output, sizeof(output)) : Null(env);
}

napi_value CoreInputOwnershipFree(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    void* raw = nullptr;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        napi_get_value_external(env, args[0], &raw) != napi_ok || raw == nullptr) {
        return Throw(env, "invalid Rust input ownership handle");
    }
    (void)static_cast<InputOwnershipOwner*>(raw)->Close();
    napi_value output = nullptr;
    napi_get_undefined(env, &output);
    return output;
}

} // namespace

void RegisterCoreInputOwnershipNapi(napi_env env, napi_value exports) {
    napi_property_descriptor descriptors[] = {
        {"coreInputOwnershipAbiVersion", nullptr, CoreInputOwnershipAbiVersion, nullptr, nullptr,
         nullptr, napi_default, nullptr},
        {"coreInputOwnershipNew", nullptr, CoreInputOwnershipNew, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreInputOwnershipApply", nullptr, CoreInputOwnershipApply, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreInputOwnershipSnapshot", nullptr, CoreInputOwnershipSnapshot, nullptr, nullptr,
         nullptr, napi_default, nullptr},
        {"coreInputResetWireEncode", nullptr, CoreInputResetWireEncode, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreInputResetWireDecode", nullptr, CoreInputResetWireDecode, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreSessionControlWireEncode", nullptr, CoreSessionControlWireEncode, nullptr, nullptr,
         nullptr, napi_default, nullptr},
        {"coreSessionControlWireDecode", nullptr, CoreSessionControlWireDecode, nullptr, nullptr,
         nullptr, napi_default, nullptr},
        {"coreInputOwnershipFree", nullptr, CoreInputOwnershipFree, nullptr, nullptr, nullptr,
         napi_default, nullptr},
    };
    if (napi_define_properties(env, exports, sizeof(descriptors) / sizeof(descriptors[0]),
                               descriptors) != napi_ok) {
        napi_throw_error(env, nullptr, "failed to register Rust input ownership NAPI");
    }
}
