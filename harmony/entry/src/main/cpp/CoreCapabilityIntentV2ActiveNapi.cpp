#include "CoreCapabilityIntentV2ActiveNapi.h"

#include "CoreCapabilityIntentV2ActiveBridge.h"

#include <array>
#include <cstdint>
#include <cstring>
#include <new>

namespace {

using superconnect::capability_intent_v2::ActiveOwner;

constexpr std::size_t kIntentMaxWireBytes = 1024;
constexpr std::size_t kProfileMaxWireBytes = 768;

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
        static_cast<std::uint8_t*>(data) != static_cast<std::uint8_t*>(buffer_data) + offset) {
        return false;
    }
    std::memcpy(output, data, sizeof(Value));
    return true;
}

bool ReadBytes(napi_env env, napi_value input, const std::uint8_t** bytes,
               std::size_t* length, std::size_t maximum) {
    if (bytes == nullptr || length == nullptr) return false;
    napi_typedarray_type type;
    void* data = nullptr;
    napi_value buffer = nullptr;
    std::size_t offset = 0;
    if (napi_get_typedarray_info(env, input, &type, length, &data, &buffer, &offset) != napi_ok ||
        type != napi_uint8_array || *length > maximum || (*length != 0 && data == nullptr)) {
        return false;
    }
    void* buffer_data = nullptr;
    std::size_t buffer_length = 0;
    if (napi_get_arraybuffer_info(env, buffer, &buffer_data, &buffer_length) != napi_ok ||
        offset > buffer_length || *length > buffer_length - offset ||
        (*length != 0 && static_cast<std::uint8_t*>(data) !=
            static_cast<std::uint8_t*>(buffer_data) + offset)) {
        return false;
    }
    *bytes = static_cast<const std::uint8_t*>(data);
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
        ? output
        : nullptr;
}

template<std::size_t Maximum, typename Value, typename Encode>
napi_value EncodeWireBytes(napi_env env, const Value& value, Encode encode) {
    std::size_t needed = 0;
    ScStatus status = encode(&value, static_cast<std::uint8_t*>(nullptr), 0, &needed);
    if (status == SC_INVALID_ARGUMENT) return Null(env);
    if (status != SC_BUFFER_TOO_SMALL || needed == 0 || needed > Maximum) {
        return Throw(env, "Rust capability intent wire sizing failed");
    }
    const std::size_t expected = needed;
    std::array<std::uint8_t, Maximum> output{};
    status = encode(&value, output.data(), expected, &needed);
    if (status != SC_OK || needed != expected) {
        return Throw(env, "Rust capability intent wire encoding failed");
    }
    return CreateBytes(env, output.data(), expected);
}

template<std::size_t Maximum, typename Value, typename Decode>
napi_value DecodeWireBytes(napi_env env, napi_value input, Value* output, Decode decode) {
    const std::uint8_t* bytes = nullptr;
    std::size_t length = 0;
    if (output == nullptr || !ReadBytes(env, input, &bytes, &length, Maximum)) return Null(env);
    const ScStatus status = decode(bytes, length, output);
    if (status == SC_INVALID_ARGUMENT) return Null(env);
    if (status != SC_OK) return Throw(env, "Rust capability intent wire decoding failed");
    return CreateBytes(env, output, sizeof(*output));
}

ActiveOwner* ReadOwner(napi_env env, napi_value value) {
    void* raw = nullptr;
    if (napi_get_value_external(env, value, &raw) != napi_ok || raw == nullptr) return nullptr;
    auto* owner = static_cast<ActiveOwner*>(raw);
    return owner->IsOpen() ? owner : nullptr;
}

void FinalizeOwner(napi_env /*env*/, void* data, void* /*hint*/) {
    delete static_cast<ActiveOwner*>(data);
}

napi_value AbiVersion(napi_env env, napi_callback_info info) {
    std::size_t argc = 0;
    if (napi_get_cb_info(env, info, &argc, nullptr, nullptr, nullptr) != napi_ok || argc != 0) {
        return Throw(env, "coreCapabilityIntentV2AbiVersion takes no arguments");
    }
    napi_value output = nullptr;
    return napi_create_uint32(env, sc_harmony_capability_intent_v2_active_marker_v2(), &output) ==
            napi_ok
        ? output
        : nullptr;
}

napi_value New(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScCapabilityIntentConfigV2 config{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadExactBytes(env, args[0], &config)) {
        return Throw(env, "invalid Rust capability intent v2 configuration");
    }
    auto* owner = new (std::nothrow) ActiveOwner(config);
    if (owner == nullptr || !owner->IsOpen()) {
        delete owner;
        return Throw(env, "Rust capability intent v2 creation failed");
    }
    napi_value output = nullptr;
    if (napi_create_external(env, owner, FinalizeOwner, nullptr, &output) != napi_ok) {
        delete owner;
        return nullptr;
    }
    return output;
}

napi_value Apply(napi_env env, napi_callback_info info) {
    std::size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    ScCapabilityIntentEventV2 event{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 2) {
        return Throw(env, "coreCapabilityIntentV2Apply requires handle and event");
    }
    ActiveOwner* owner = ReadOwner(env, args[0]);
    if (owner == nullptr || !ReadExactBytes(env, args[1], &event)) {
        return Throw(env, "invalid Rust capability intent v2 event");
    }
    std::array<ScCapabilityIntentEffectV2, SC_CAPABILITY_INTENT_MAX_EFFECTS_V2> effects{};
    std::size_t count = 0;
    if (owner->Apply(event, effects.data(), effects.size(), &count) != SC_OK ||
        count > effects.size()) {
        return Throw(env, "Rust capability intent v2 apply failed");
    }
    return CreateBytes(env, effects.data(), count * sizeof(ScCapabilityIntentEffectV2));
}

napi_value Snapshot(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Throw(env, "coreCapabilityIntentV2Snapshot requires handle");
    }
    ActiveOwner* owner = ReadOwner(env, args[0]);
    if (owner == nullptr) return Throw(env, "invalid Rust capability intent v2 handle");
    const ScCapabilityIntentSnapshotV2 snapshot = owner->Snapshot();
    if (snapshot.struct_size != sizeof(snapshot) ||
        snapshot.api_version != SC_CAPABILITY_INTENT_API_VERSION_V2) {
        return Throw(env, "Rust capability intent v2 snapshot failed");
    }
    return CreateBytes(env, &snapshot, sizeof(snapshot));
}

napi_value Free(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    void* raw = nullptr;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        napi_get_value_external(env, args[0], &raw) != napi_ok || raw == nullptr) {
        return Throw(env, "invalid Rust capability intent v2 handle");
    }
    (void)static_cast<ActiveOwner*>(raw)->Close();
    napi_value output = nullptr;
    napi_get_undefined(env, &output);
    return output;
}

napi_value WireEncode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScCapabilityIntentEventV2 event{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadExactBytes(env, args[0], &event)) {
        return Null(env);
    }
    return EncodeWireBytes<kIntentMaxWireBytes>(env, event, [](const auto* value, auto* output, auto capacity,
                                          auto* needed) {
        return ::sc_capability_intent_wire_encode_v2(value, output, capacity, needed);
    });
}

napi_value WireDecode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScCapabilityIntentEventV2 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_CAPABILITY_INTENT_API_VERSION_V2;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Null(env);
    }
    return DecodeWireBytes<kIntentMaxWireBytes>(env, args[0], &event, [](const auto* bytes, auto length, auto* value) {
        return ::sc_capability_intent_wire_decode_v2(bytes, length, value);
    });
}

napi_value ProfileWireEncode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScCapabilityIntentProfileV2 profile{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadExactBytes(env, args[0], &profile)) {
        return Null(env);
    }
    return EncodeWireBytes<kProfileMaxWireBytes>(env, profile, [](const auto* value, auto* output, auto capacity,
                                            auto* needed) {
        return ::sc_capability_intent_profile_wire_encode_v2(value, output, capacity, needed);
    });
}

napi_value ProfileWireDecode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScCapabilityIntentProfileV2 profile{};
    profile.struct_size = sizeof(profile);
    profile.api_version = SC_CAPABILITY_INTENT_API_VERSION_V2;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Null(env);
    }
    return DecodeWireBytes<kProfileMaxWireBytes>(env, args[0], &profile, [](const auto* bytes, auto length, auto* value) {
        return ::sc_capability_intent_profile_wire_decode_v2(bytes, length, value);
    });
}

} // namespace

void RegisterCoreCapabilityIntentV2ActiveNapi(napi_env env, napi_value exports) {
    napi_property_descriptor descriptors[] = {
        {"coreCapabilityIntentV2AbiVersion", nullptr, AbiVersion, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreCapabilityIntentV2New", nullptr, New, nullptr, nullptr, nullptr, napi_default,
         nullptr},
        {"coreCapabilityIntentV2Apply", nullptr, Apply, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreCapabilityIntentV2Snapshot", nullptr, Snapshot, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreCapabilityIntentV2Free", nullptr, Free, nullptr, nullptr, nullptr, napi_default,
         nullptr},
        {"coreCapabilityIntentV2WireEncode", nullptr, WireEncode, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreCapabilityIntentV2WireDecode", nullptr, WireDecode, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreCapabilityIntentV2ProfileWireEncode", nullptr, ProfileWireEncode, nullptr, nullptr,
         nullptr, napi_default, nullptr},
        {"coreCapabilityIntentV2ProfileWireDecode", nullptr, ProfileWireDecode, nullptr, nullptr,
         nullptr, napi_default, nullptr},
    };
    if (napi_define_properties(env, exports, sizeof(descriptors) / sizeof(descriptors[0]),
                               descriptors) != napi_ok) {
        napi_throw_error(env, nullptr, "failed to register Rust capability intent v2 NAPI");
    }
}
