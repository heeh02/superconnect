#include "CoreListenerNapi.h"

#include "CoreListenerActiveBridge.h"

#include <array>
#include <cstdint>
#include <cstring>
#include <new>

namespace {

using superconnect::listener::ListenerOwner;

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
    if (bytes == nullptr && length != 0) return nullptr;
    napi_value buffer = nullptr;
    void* destination = nullptr;
    napi_value output = nullptr;
    if (napi_create_arraybuffer(env, length, &destination, &buffer) != napi_ok ||
        (length != 0 && destination == nullptr)) {
        return nullptr;
    }
    if (length != 0) std::memcpy(destination, bytes, length);
    return napi_create_typedarray(env, napi_uint8_array, length, buffer, 0, &output) == napi_ok
        ? output : nullptr;
}

ListenerOwner* ReadOwner(napi_env env, napi_value value) {
    void* raw = nullptr;
    if (napi_get_value_external(env, value, &raw) != napi_ok || raw == nullptr) return nullptr;
    auto* owner = static_cast<ListenerOwner*>(raw);
    return owner->IsOpen() ? owner : nullptr;
}

void FinalizeOwner(napi_env /*env*/, void* data, void* /*hint*/) {
    delete static_cast<ListenerOwner*>(data);
}

napi_value CoreListenerAbiVersion(napi_env env, napi_callback_info info) {
    std::size_t argc = 0;
    if (napi_get_cb_info(env, info, &argc, nullptr, nullptr, nullptr) != napi_ok || argc != 0) {
        return Throw(env, "coreListenerAbiVersion takes no arguments");
    }
    napi_value output = nullptr;
    return napi_create_uint32(env, sc_harmony_listener_active_marker_v1(), &output) == napi_ok
        ? output : nullptr;
}

napi_value CoreListenerNew(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScListenerLifecycleConfigV1 config{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadExactBytes(env, args[0], &config)) {
        return Throw(env, "invalid Rust listener configuration");
    }
    auto* owner = new (std::nothrow) ListenerOwner(config);
    if (owner == nullptr || !owner->IsOpen()) {
        delete owner;
        return Throw(env, "Rust listener creation failed");
    }
    napi_value output = nullptr;
    if (napi_create_external(env, owner, FinalizeOwner, nullptr, &output) != napi_ok) {
        delete owner;
        return nullptr;
    }
    return output;
}

napi_value CoreListenerApply(napi_env env, napi_callback_info info) {
    std::size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    ScListenerLifecycleEventV1 event{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 2) {
        return Throw(env, "coreListenerApply requires handle and event");
    }
    ListenerOwner* owner = ReadOwner(env, args[0]);
    if (owner == nullptr || !ReadExactBytes(env, args[1], &event)) {
        return Throw(env, "invalid Rust listener event");
    }
    std::array<ScListenerLifecycleEffectV1, SC_LISTENER_MAX_EFFECTS> effects{};
    std::uint32_t count = 0;
    if (owner->Apply(event, effects.data(), effects.size(), &count) != SC_OK ||
        count > effects.size()) {
        return Throw(env, "Rust listener apply failed");
    }
    return CreateBytes(env, effects.data(), count * sizeof(ScListenerLifecycleEffectV1));
}

napi_value CoreListenerSnapshot(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Throw(env, "coreListenerSnapshot requires handle");
    }
    ListenerOwner* owner = ReadOwner(env, args[0]);
    if (owner == nullptr) return Throw(env, "invalid Rust listener handle");
    const ScListenerLifecycleSnapshotV1 snapshot = owner->Snapshot();
    if (snapshot.struct_size != sizeof(snapshot) || snapshot.api_version != SC_API_VERSION_V1) {
        return Throw(env, "Rust listener snapshot failed");
    }
    return CreateBytes(env, &snapshot, sizeof(snapshot));
}

napi_value CoreListenerFree(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    void* raw = nullptr;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        napi_get_value_external(env, args[0], &raw) != napi_ok || raw == nullptr) {
        return Throw(env, "invalid Rust listener handle");
    }
    (void)static_cast<ListenerOwner*>(raw)->Close();
    napi_value output = nullptr;
    napi_get_undefined(env, &output);
    return output;
}

} // namespace

void RegisterCoreListenerNapi(napi_env env, napi_value exports) {
    napi_property_descriptor descriptors[] = {
        {"coreListenerAbiVersion", nullptr, CoreListenerAbiVersion, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreListenerNew", nullptr, CoreListenerNew, nullptr, nullptr, nullptr, napi_default,
         nullptr},
        {"coreListenerApply", nullptr, CoreListenerApply, nullptr, nullptr, nullptr, napi_default,
         nullptr},
        {"coreListenerSnapshot", nullptr, CoreListenerSnapshot, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreListenerFree", nullptr, CoreListenerFree, nullptr, nullptr, nullptr, napi_default,
         nullptr},
    };
    if (napi_define_properties(env, exports, sizeof(descriptors) / sizeof(descriptors[0]),
                               descriptors) != napi_ok) {
        napi_throw_error(env, nullptr, "failed to register Rust listener NAPI");
    }
}
