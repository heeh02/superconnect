#include "CoreConnectionRecoveryNapi.h"

#include "CoreConnectionRecoveryActiveBridge.h"

#include <array>
#include <cstdint>
#include <cstring>
#include <new>

namespace {

using superconnect::source_recovery::ConnectionOwner;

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
        type != napi_uint8_array || length != sizeof(Value) || data == nullptr) return false;
    void* base = nullptr;
    std::size_t capacity = 0;
    if (napi_get_arraybuffer_info(env, buffer, &base, &capacity) != napi_ok || base == nullptr ||
        offset > capacity || sizeof(Value) > capacity - offset ||
        static_cast<std::uint8_t*>(data) != static_cast<std::uint8_t*>(base) + offset) return false;
    std::memcpy(output, data, sizeof(Value));
    return true;
}

napi_value CreateBytes(napi_env env, const void* bytes, std::size_t length) {
    napi_value buffer = nullptr;
    void* destination = nullptr;
    napi_value output = nullptr;
    if ((bytes == nullptr && length != 0) ||
        napi_create_arraybuffer(env, length, &destination, &buffer) != napi_ok ||
        (length != 0 && destination == nullptr)) return nullptr;
    if (length != 0) std::memcpy(destination, bytes, length);
    return napi_create_typedarray(env, napi_uint8_array, length, buffer, 0, &output) == napi_ok
        ? output : nullptr;
}

ConnectionOwner* ReadOwner(napi_env env, napi_value value) {
    void* raw = nullptr;
    if (napi_get_value_external(env, value, &raw) != napi_ok || raw == nullptr) return nullptr;
    auto* owner = static_cast<ConnectionOwner*>(raw);
    return owner->IsOpen() ? owner : nullptr;
}

void FinalizeOwner(napi_env /*env*/, void* data, void* /*hint*/) {
    delete static_cast<ConnectionOwner*>(data);
}

napi_value AbiVersion(napi_env env, napi_callback_info info) {
    std::size_t argc = 0;
    if (napi_get_cb_info(env, info, &argc, nullptr, nullptr, nullptr) != napi_ok || argc != 0) {
        return Throw(env, "coreConnectionRecoveryAbiVersion takes no arguments");
    }
    napi_value output = nullptr;
    return napi_create_uint32(env, sc_harmony_connection_recovery_active_marker_v1(), &output) == napi_ok
        ? output : nullptr;
}

napi_value New(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScConnectionRecoveryConfigV1 config{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadExactBytes(env, args[0], &config)) return Throw(env, "invalid Rust connection recovery config");
    auto* owner = new (std::nothrow) ConnectionOwner(config);
    if (owner == nullptr || !owner->IsOpen()) {
        delete owner;
        return Throw(env, "Rust connection recovery creation failed");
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
    ScConnectionRecoveryEventV1 event{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 2) {
        return Throw(env, "coreConnectionRecoveryApply requires handle and event");
    }
    ConnectionOwner* owner = ReadOwner(env, args[0]);
    if (owner == nullptr || !ReadExactBytes(env, args[1], &event)) {
        return Throw(env, "invalid Rust connection recovery event");
    }
    std::array<ScConnectionRecoveryEffectV1, SC_CONNECTION_MAX_EFFECTS> effects{};
    std::uint32_t count = 0;
    if (owner->Apply(event, effects.data(), effects.size(), &count) != SC_OK ||
        count > effects.size()) return Throw(env, "Rust connection recovery apply failed");
    return CreateBytes(env, effects.data(), count * sizeof(ScConnectionRecoveryEffectV1));
}

napi_value Snapshot(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Throw(env, "coreConnectionRecoverySnapshot requires handle");
    }
    ConnectionOwner* owner = ReadOwner(env, args[0]);
    if (owner == nullptr) return Throw(env, "invalid Rust connection recovery handle");
    const ScConnectionRecoverySnapshotV1 snapshot = owner->Snapshot();
    if (snapshot.struct_size != sizeof(snapshot) || snapshot.api_version != SC_API_VERSION_V1) {
        return Throw(env, "Rust connection recovery snapshot failed");
    }
    return CreateBytes(env, &snapshot, sizeof(snapshot));
}

napi_value Free(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    void* raw = nullptr;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        napi_get_value_external(env, args[0], &raw) != napi_ok || raw == nullptr) {
        return Throw(env, "invalid Rust connection recovery handle");
    }
    (void)static_cast<ConnectionOwner*>(raw)->Close();
    napi_value output = nullptr;
    napi_get_undefined(env, &output);
    return output;
}

} // namespace

void RegisterCoreConnectionRecoveryNapi(napi_env env, napi_value exports) {
    napi_property_descriptor descriptors[] = {
        {"coreConnectionRecoveryAbiVersion", nullptr, AbiVersion, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreConnectionRecoveryNew", nullptr, New, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreConnectionRecoveryApply", nullptr, Apply, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreConnectionRecoverySnapshot", nullptr, Snapshot, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreConnectionRecoveryFree", nullptr, Free, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    if (napi_define_properties(env, exports,
                               sizeof(descriptors) / sizeof(descriptors[0]), descriptors) != napi_ok) {
        napi_throw_error(env, nullptr, "failed to register Rust connection recovery NAPI");
    }
}
