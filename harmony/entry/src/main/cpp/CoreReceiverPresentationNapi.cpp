#include "CoreReceiverPresentationNapi.h"

#include "CoreReceiverPresentationActiveBridge.h"

#include <cstdint>
#include <cstring>
#include <new>

namespace {

using superconnect::receiver_presentation::ReceiverPresentationOwner;

napi_value Throw(napi_env env, const char* message) {
    napi_throw_error(env, nullptr, message);
    return nullptr;
}

template<typename Value>
bool ReadExactBytes(napi_env env, napi_value input, Value* output) {
    if (input == nullptr || output == nullptr) return false;
    napi_typedarray_type type;
    std::size_t length = 0;
    void* data = nullptr;
    napi_value buffer = nullptr;
    std::size_t offset = 0;
    if (napi_get_typedarray_info(env, input, &type, &length, &data, &buffer, &offset) != napi_ok ||
        type != napi_uint8_array || length != sizeof(Value) || data == nullptr) {
        return false;
    }
    void* bufferData = nullptr;
    std::size_t bufferLength = 0;
    if (napi_get_arraybuffer_info(env, buffer, &bufferData, &bufferLength) != napi_ok ||
        bufferData == nullptr || offset > bufferLength || sizeof(Value) > bufferLength - offset ||
        static_cast<std::uint8_t*>(data) != static_cast<std::uint8_t*>(bufferData) + offset) {
        return false;
    }
    std::memcpy(output, data, sizeof(Value));
    return true;
}

napi_value CreateBytes(napi_env env, const void* bytes, std::size_t length) {
    if (bytes == nullptr) return nullptr;
    napi_value buffer = nullptr;
    napi_value output = nullptr;
    void* destination = nullptr;
    if (napi_create_arraybuffer(env, length, &destination, &buffer) != napi_ok ||
        destination == nullptr) {
        return nullptr;
    }
    std::memcpy(destination, bytes, length);
    return napi_create_typedarray(env, napi_uint8_array, length, buffer, 0, &output) == napi_ok
        ? output : nullptr;
}

ReceiverPresentationOwner* ReadOwner(napi_env env, napi_value value) {
    void* raw = nullptr;
    if (value == nullptr || napi_get_value_external(env, value, &raw) != napi_ok || raw == nullptr) {
        return nullptr;
    }
    auto* owner = static_cast<ReceiverPresentationOwner*>(raw);
    return owner->IsOpen() ? owner : nullptr;
}

void FinalizeOwner(napi_env, void* data, void*) {
    delete static_cast<ReceiverPresentationOwner*>(data);
}

napi_value CoreReceiverPresentationAbiVersion(napi_env env, napi_callback_info info) {
    std::size_t argc = 0;
    if (napi_get_cb_info(env, info, &argc, nullptr, nullptr, nullptr) != napi_ok || argc != 0) {
        return Throw(env, "coreReceiverPresentationAbiVersion takes no arguments");
    }
    napi_value output = nullptr;
    return napi_create_uint32(env, sc_harmony_receiver_presentation_active_marker_v1(), &output) ==
        napi_ok ? output : nullptr;
}

napi_value CoreReceiverPresentationNew(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScReceiverPresentationConfigV1 config{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadExactBytes(env, args[0], &config)) {
        return Throw(env, "invalid Rust receiver presentation configuration");
    }
    auto* owner = new (std::nothrow) ReceiverPresentationOwner(config);
    if (owner == nullptr || !owner->IsOpen()) {
        delete owner;
        return Throw(env, "Rust receiver presentation creation failed");
    }
    napi_value output = nullptr;
    if (napi_create_external(env, owner, FinalizeOwner, nullptr, &output) != napi_ok) {
        delete owner;
        return nullptr;
    }
    return output;
}

napi_value CoreReceiverPresentationApply(napi_env env, napi_callback_info info) {
    std::size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    ScReceiverPresentationEventV1 event{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 2) {
        return Throw(env, "coreReceiverPresentationApply requires handle and event");
    }
    ReceiverPresentationOwner* owner = ReadOwner(env, args[0]);
    if (owner == nullptr || !ReadExactBytes(env, args[1], &event)) {
        return Throw(env, "invalid Rust receiver presentation event");
    }
    ScReceiverPresentationUpdateV1 update{};
    if (owner->Apply(event, &update) != SC_OK) {
        return Throw(env, "Rust receiver presentation apply failed");
    }
    return CreateBytes(env, &update, sizeof(update));
}

napi_value CoreReceiverPresentationSnapshot(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Throw(env, "coreReceiverPresentationSnapshot requires handle");
    }
    ReceiverPresentationOwner* owner = ReadOwner(env, args[0]);
    if (owner == nullptr) return Throw(env, "invalid Rust receiver presentation handle");
    const ScReceiverPresentationSnapshotV1 snapshot = owner->Snapshot();
    if (snapshot.struct_size != sizeof(snapshot) || snapshot.api_version != SC_API_VERSION_V1) {
        return Throw(env, "Rust receiver presentation snapshot failed");
    }
    return CreateBytes(env, &snapshot, sizeof(snapshot));
}

napi_value CoreReceiverPresentationFree(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    void* raw = nullptr;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        napi_get_value_external(env, args[0], &raw) != napi_ok || raw == nullptr) {
        return Throw(env, "invalid Rust receiver presentation handle");
    }
    (void)static_cast<ReceiverPresentationOwner*>(raw)->Close();
    napi_value output = nullptr;
    napi_get_undefined(env, &output);
    return output;
}

}  // namespace

void RegisterCoreReceiverPresentationNapi(napi_env env, napi_value exports) {
    napi_property_descriptor descriptors[] = {
        {"coreReceiverPresentationAbiVersion", nullptr, CoreReceiverPresentationAbiVersion,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreReceiverPresentationNew", nullptr, CoreReceiverPresentationNew,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreReceiverPresentationApply", nullptr, CoreReceiverPresentationApply,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreReceiverPresentationSnapshot", nullptr, CoreReceiverPresentationSnapshot,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreReceiverPresentationFree", nullptr, CoreReceiverPresentationFree,
         nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    if (napi_define_properties(env, exports, sizeof(descriptors) / sizeof(descriptors[0]),
                               descriptors) != napi_ok) {
        napi_throw_error(env, nullptr, "failed to register Rust receiver presentation NAPI");
    }
}
