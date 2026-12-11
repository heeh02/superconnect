#include "CoreSessionNapi.h"

#include "CoreSessionActiveBridge.h"
#include "superconnect_control_envelope.h"

#include <array>
#include <cstdint>
#include <cstring>
#include <new>
#include <vector>

namespace {

using superconnect::session::SessionOwner;

void SecureZeroBytes(void* value, std::size_t length) {
    auto* bytes = static_cast<volatile std::uint8_t*>(value);
    for (std::size_t index = 0; index < length; ++index) bytes[index] = 0;
}

template<typename Value>
class ScopedZero final {
public:
    explicit ScopedZero(Value& value) : value_(&value) {}
    ~ScopedZero() { SecureZeroBytes(value_, sizeof(Value)); }
    ScopedZero(const ScopedZero&) = delete;
    ScopedZero& operator=(const ScopedZero&) = delete;
private:
    Value* value_;
};

class ScopedVectorZero final {
public:
    explicit ScopedVectorZero(std::vector<std::uint8_t>& value) : value_(&value) {}
    ~ScopedVectorZero() {
        if (!value_->empty()) SecureZeroBytes(value_->data(), value_->size());
    }
    ScopedVectorZero(const ScopedVectorZero&) = delete;
    ScopedVectorZero& operator=(const ScopedVectorZero&) = delete;
private:
    std::vector<std::uint8_t>* value_;
};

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
                      std::size_t* length, std::size_t maximum) {
    napi_typedarray_type type;
    void* data = nullptr;
    napi_value buffer = nullptr;
    std::size_t offset = 0;
    if (output == nullptr || length == nullptr || input == nullptr ||
        napi_get_typedarray_info(env, input, &type, length, &data, &buffer, &offset) != napi_ok ||
        type != napi_uint8_array || *length > maximum ||
        (*length != 0 && data == nullptr)) return false;
    void* base = nullptr;
    std::size_t capacity = 0;
    if (napi_get_arraybuffer_info(env, buffer, &base, &capacity) != napi_ok || offset > capacity ||
        *length > capacity - offset || (*length != 0 && static_cast<std::uint8_t*>(data) !=
            static_cast<std::uint8_t*>(base) + offset)) return false;
    *output = *length == 0 ? nullptr : static_cast<const std::uint8_t*>(data);
    return true;
}

napi_value CreateBytes(napi_env env, const void* bytes, std::size_t length) {
    if (bytes == nullptr && length != 0) return nullptr;
    napi_value buffer = nullptr;
    void* destination = nullptr;
    napi_value output = nullptr;
    if (napi_create_arraybuffer(env, length, &destination, &buffer) != napi_ok ||
        (length != 0 && destination == nullptr)) {
        return nullptr;
    }
    if (length != 0) std::memcpy(destination, bytes, length);
    if (napi_create_typedarray(env, napi_uint8_array, length, buffer, 0, &output) != napi_ok) {
        if (length != 0) SecureZeroBytes(destination, length);
        return nullptr;
    }
    return output;
}

SessionOwner* ReadOwner(napi_env env, napi_value value) {
    void* raw = nullptr;
    if (napi_get_value_external(env, value, &raw) != napi_ok || raw == nullptr) return nullptr;
    auto* owner = static_cast<SessionOwner*>(raw);
    return owner->IsOpen() ? owner : nullptr;
}

void FinalizeOwner(napi_env /*env*/, void* data, void* /*hint*/) {
    delete static_cast<SessionOwner*>(data);
}

napi_value CoreSessionAbiVersion(napi_env env, napi_callback_info info) {
    std::size_t argc = 0;
    if (napi_get_cb_info(env, info, &argc, nullptr, nullptr, nullptr) != napi_ok || argc != 0) {
        return Throw(env, "coreSessionAbiVersion takes no arguments");
    }
    napi_value output = nullptr;
    return napi_create_uint32(env, sc_harmony_session_active_marker_v1(), &output) == napi_ok
        ? output : nullptr;
}

napi_value CoreSessionNew(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScSessionConfigV1 config{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadExactBytes(env, args[0], &config)) {
        return Throw(env, "invalid Rust session configuration");
    }
    auto* owner = new (std::nothrow) SessionOwner(config);
    if (owner == nullptr || !owner->IsOpen()) {
        delete owner;
        return Throw(env, "Rust session creation failed");
    }
    napi_value output = nullptr;
    if (napi_create_external(env, owner, FinalizeOwner, nullptr, &output) != napi_ok) {
        delete owner;
        return nullptr;
    }
    return output;
}

napi_value CoreSessionApply(napi_env env, napi_callback_info info) {
    std::size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    ScSessionEventV1 event{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 2) {
        return Throw(env, "coreSessionApply requires handle and event");
    }
    SessionOwner* owner = ReadOwner(env, args[0]);
    if (owner == nullptr || !ReadExactBytes(env, args[1], &event)) {
        return Throw(env, "invalid Rust session event");
    }
    std::array<ScSessionEffectV1, SC_SESSION_MAX_EFFECTS_V1> effects{};
    uint32_t count = 0;
    if (owner->Apply(event, effects.data(), effects.size(), &count) != SC_OK ||
        count > effects.size()) {
        return Throw(env, "Rust session apply failed");
    }
    return CreateBytes(env, effects.data(), count * sizeof(ScSessionEffectV1));
}

napi_value CoreSessionSnapshot(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Throw(env, "coreSessionSnapshot requires handle");
    }
    SessionOwner* owner = ReadOwner(env, args[0]);
    if (owner == nullptr) return Throw(env, "invalid Rust session handle");
    const ScSessionSnapshotV1 snapshot = owner->Snapshot();
    if (snapshot.struct_size != sizeof(snapshot) || snapshot.api_version != SC_API_VERSION_V1) {
        return Throw(env, "Rust session snapshot failed");
    }
    return CreateBytes(env, &snapshot, sizeof(snapshot));
}

napi_value CoreSessionHelloWireEncode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScSessionHelloWireV1 value{};
    ScopedZero value_zero(value);
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadExactBytes(env, args[0], &value)) return Throw(env, "invalid session hello record");
    std::size_t needed = 0;
    if (sc_session_hello_wire_encode_v1(&value, nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL ||
        needed == 0 || needed > 4096) return Null(env);
    std::array<std::uint8_t, 4096> output{};
    ScopedZero output_zero(output);
    const std::size_t capacity = needed;
    if (sc_session_hello_wire_encode_v1(&value, output.data(), capacity, &needed) != SC_OK ||
        needed != capacity) return Null(env);
    return CreateBytes(env, output.data(), needed);
}

napi_value CoreSessionHelloWireDecode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    const std::uint8_t* input = nullptr;
    std::size_t length = 0;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadBoundedBytes(env, args[0], &input, &length, 4096)) return Null(env);
    ScSessionHelloWireV1 output{};
    ScopedZero output_zero(output);
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    return sc_session_hello_wire_decode_v1(input, length, &output) == SC_OK
        ? CreateBytes(env, &output, sizeof(output)) : Null(env);
}

template<typename Encode>
napi_value EncodeBytes(napi_env env, std::size_t maximum, Encode encode) {
    std::size_t needed = 0;
    if (encode(nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL || needed == 0 || needed > maximum) {
        return Null(env);
    }
    std::vector<std::uint8_t> output(needed);
    ScopedVectorZero output_zero(output);
    const std::size_t expected = needed;
    if (encode(output.data(), output.size(), &needed) != SC_OK || needed != expected) {
        return Null(env);
    }
    return CreateBytes(env, output.data(), output.size());
}

napi_value CoreControlEnvelopeDecode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    const std::uint8_t* input = nullptr;
    std::size_t length = 0;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadBoundedBytes(env, args[0], &input, &length, SC_CONTROL_ENVELOPE_MAX_BYTES_V1)) {
        return Null(env);
    }
    ScControlEnvelopeV1 output{};
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    return sc_control_envelope_decode_v1(input, length, &output) == SC_OK
        ? CreateBytes(env, &output, sizeof(output)) : Null(env);
}

napi_value CoreControlCapsUpdateEncode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScControlCapsUpdateV1 value{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadExactBytes(env, args[0], &value)) return Throw(env, "invalid caps update record");
    return EncodeBytes(env, 4096,
        [&](std::uint8_t* output, std::size_t capacity, std::size_t* needed) {
            return sc_control_caps_update_wire_encode_v1(
                &value, output, capacity, needed);
        });
}

napi_value CoreControlTextEncode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    const std::uint8_t* input = nullptr;
    std::size_t length = 0;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadBoundedBytes(env, args[0], &input, &length, 4096)) return Null(env);
    return EncodeBytes(env, SC_CONTROL_ENVELOPE_MAX_BYTES_V1,
        [&](std::uint8_t* output, std::size_t capacity, std::size_t* needed) {
            return sc_control_text_wire_encode_v1(
                input, length, output, capacity, needed);
        });
}

napi_value CoreControlErrorEncode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    std::uint32_t reason = 0;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        napi_get_value_uint32(env, args[0], &reason) != napi_ok) return Null(env);
    return EncodeBytes(env, 512,
        [&](std::uint8_t* output, std::size_t capacity, std::size_t* needed) {
            return sc_control_error_wire_encode_v1(reason, output, capacity, needed);
        });
}

napi_value CoreControlSessionFatalErrorEncode(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    std::uint32_t reason = 0;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        napi_get_value_uint32(env, args[0], &reason) != napi_ok) return Null(env);
    return EncodeBytes(env, 512,
        [&](std::uint8_t* output, std::size_t capacity, std::size_t* needed) {
            return sc_control_session_fatal_error_wire_encode_v1(
                reason, output, capacity, needed);
        });
}

napi_value CoreControlUdpAuxEncode(napi_env env, napi_callback_info info) {
    std::size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    std::uint32_t kind = 0;
    std::uint32_t operation = 0;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 2 ||
        napi_get_value_uint32(env, args[0], &kind) != napi_ok ||
        napi_get_value_uint32(env, args[1], &operation) != napi_ok) return Null(env);
    return EncodeBytes(env, 256,
        [&](std::uint8_t* output, std::size_t capacity, std::size_t* needed) {
            return sc_control_udp_aux_wire_encode_v1(kind, operation, output, capacity, needed);
        });
}

napi_value CoreControlAuxAnchorAcceptedEncode(napi_env env, napi_callback_info info) {
    std::size_t argc = 3;
    napi_value args[3] = {nullptr, nullptr, nullptr};
    std::uint32_t generation_high = 0;
    std::uint32_t generation_low = 0;
    std::uint32_t source_frame_id = 0;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 3 ||
        napi_get_value_uint32(env, args[0], &generation_high) != napi_ok ||
        napi_get_value_uint32(env, args[1], &generation_low) != napi_ok ||
        napi_get_value_uint32(env, args[2], &source_frame_id) != napi_ok) return Null(env);
    const std::uint64_t generation = std::uint64_t{generation_high} << 32 | generation_low;
    return EncodeBytes(env, 256,
        [&](std::uint8_t* output, std::size_t capacity, std::size_t* needed) {
            return sc_control_aux_anchor_accepted_wire_encode_v1(
                generation, source_frame_id, output, capacity, needed);
        });
}

napi_value CoreSessionFree(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    void* raw = nullptr;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        napi_get_value_external(env, args[0], &raw) != napi_ok || raw == nullptr) {
        return Throw(env, "invalid Rust session handle");
    }
    (void)static_cast<SessionOwner*>(raw)->Close();
    napi_value output = nullptr;
    napi_get_undefined(env, &output);
    return output;
}

} // namespace

void RegisterCoreSessionNapi(napi_env env, napi_value exports) {
    napi_property_descriptor descriptors[] = {
        {"coreSessionAbiVersion", nullptr, CoreSessionAbiVersion, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreSessionNew", nullptr, CoreSessionNew, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreSessionApply", nullptr, CoreSessionApply, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreSessionSnapshot", nullptr, CoreSessionSnapshot, nullptr, nullptr, nullptr, napi_default,
         nullptr},
        {"coreSessionHelloWireEncode", nullptr, CoreSessionHelloWireEncode, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreSessionHelloWireDecode", nullptr, CoreSessionHelloWireDecode, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreControlEnvelopeDecode", nullptr, CoreControlEnvelopeDecode, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreControlCapsUpdateEncode", nullptr, CoreControlCapsUpdateEncode, nullptr, nullptr,
         nullptr, napi_default, nullptr},
        {"coreControlTextEncode", nullptr, CoreControlTextEncode, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreControlErrorEncode", nullptr, CoreControlErrorEncode, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreControlSessionFatalErrorEncode", nullptr, CoreControlSessionFatalErrorEncode,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreControlUdpAuxEncode", nullptr, CoreControlUdpAuxEncode, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreControlAuxAnchorAcceptedEncode", nullptr, CoreControlAuxAnchorAcceptedEncode,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreSessionFree", nullptr, CoreSessionFree, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    if (napi_define_properties(env, exports, sizeof(descriptors) / sizeof(descriptors[0]),
                               descriptors) != napi_ok) {
        napi_throw_error(env, nullptr, "failed to register Rust session NAPI");
    }
}
