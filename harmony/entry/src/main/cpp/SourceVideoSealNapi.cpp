#include "SourceVideoSealNapi.h"

#include "CoreSecureConnectionOwner.h"
#include "CoreWireActiveBridge.h"

#include <array>
#include <algorithm>
#include <cstring>
#include <new>
#include <vector>

namespace {

using superconnect::napi::SecureConnectionOwner;

napi_value Throw(napi_env env, const char* message) {
    napi_throw_error(env, nullptr, message);
    return nullptr;
}

bool ReadBytes(napi_env env, napi_value input, const std::uint8_t** output,
               std::size_t* length, std::size_t maximum) {
    napi_typedarray_type type;
    void* data = nullptr;
    napi_value buffer = nullptr;
    std::size_t offset = 0;
    if (output == nullptr || length == nullptr ||
        napi_get_typedarray_info(env, input, &type, length, &data, &buffer, &offset) != napi_ok ||
        type != napi_uint8_array || *length > maximum || (*length != 0 && data == nullptr)) return false;
    void* base = nullptr;
    std::size_t capacity = 0;
    if (napi_get_arraybuffer_info(env, buffer, &base, &capacity) != napi_ok || offset > capacity ||
        *length > capacity - offset ||
        (*length != 0 && data != static_cast<std::uint8_t*>(base) + offset)) return false;
    *output = *length == 0 ? nullptr : static_cast<const std::uint8_t*>(data);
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

SecureConnectionOwner* ReadOwner(napi_env env, napi_value value) {
    void* raw = nullptr;
    if (napi_get_value_external(env, value, &raw) != napi_ok || raw == nullptr) return nullptr;
    auto* owner = static_cast<SecureConnectionOwner*>(raw);
    return owner->IsOpen() ? owner : nullptr;
}

bool ReadFields(napi_env env, napi_value value, std::array<std::uint32_t, 8>* output) {
    napi_typedarray_type type;
    std::size_t length = 0;
    void* data = nullptr;
    napi_value buffer = nullptr;
    std::size_t offset = 0;
    if (output == nullptr || napi_get_typedarray_info(env, value, &type, &length, &data, &buffer,
                                                       &offset) != napi_ok ||
        type != napi_uint32_array || length != output->size() || data == nullptr) return false;
    std::memcpy(output->data(), data, output->size() * sizeof(std::uint32_t));
    return true;
}

struct AsyncVideoSeal final {
    SecureConnectionOwner* owner = nullptr;
    napi_deferred deferred = nullptr;
    napi_async_work work = nullptr;
    napi_ref ownerRef = nullptr;
    std::array<std::uint32_t, 8> fields{};
    std::vector<std::uint8_t> payload;
    std::vector<std::uint8_t> output;
    ScStatus status = SC_INTERNAL_ERROR;
};

void ExecuteAsyncVideoSeal(napi_env, void* data) {
    auto* work = static_cast<AsyncVideoSeal*>(data);
    if (work == nullptr || work->owner == nullptr) return;
    const auto guard = work->owner->Lock();
    if (!work->owner->IsOpenLocked()) { work->status = SC_INVALID_ARGUMENT; return; }
    const std::uint64_t epoch = static_cast<std::uint64_t>(work->fields[6]) |
        (static_cast<std::uint64_t>(work->fields[7]) << 32);
    std::vector<std::uint8_t> metadata;
    work->status = superconnect::wire::EncodeVideoMeta(
        work->fields[0], work->fields[1] != 0, work->fields[2] != 0,
        work->fields[3], work->fields[4], work->fields[5], epoch, &metadata);
    if (work->status != SC_OK) return;
    std::vector<std::uint8_t> input;
    input.reserve(metadata.size() + work->payload.size());
    input.insert(input.end(), metadata.begin(), metadata.end());
    input.insert(input.end(), work->payload.begin(), work->payload.end());
    std::size_t needed = 0;
    work->status = sc_secure_connection_seal_frame_v1(
        work->owner->Get(), 1, work->fields[2] != 0 ? 1 : 0,
        input.data(), input.size(), nullptr, 0, &needed);
    if (work->status != SC_BUFFER_TOO_SMALL || needed < 6) {
        work->status = work->status == SC_OK ? SC_INTERNAL_ERROR : work->status;
        return;
    }
    try { work->output.resize(needed); } catch (const std::bad_alloc&) {
        work->status = SC_INTERNAL_ERROR; return;
    }
    work->status = sc_secure_connection_seal_frame_v1(
        work->owner->Get(), 1, work->fields[2] != 0 ? 1 : 0,
        input.data(), input.size(), work->output.data(), work->output.size(), &needed);
    if (work->status == SC_OK && needed != work->output.size()) work->status = SC_INTERNAL_ERROR;
}

void RejectAsync(napi_env env, napi_deferred deferred, const char* message) {
    napi_value text = nullptr;
    napi_value error = nullptr;
    if (napi_create_string_utf8(env, message, NAPI_AUTO_LENGTH, &text) == napi_ok &&
        napi_create_error(env, nullptr, text, &error) == napi_ok) {
        static_cast<void>(napi_reject_deferred(env, deferred, error));
    }
}

void CompleteAsyncVideoSeal(napi_env env, napi_status status, void* data) {
    auto* work = static_cast<AsyncVideoSeal*>(data);
    if (work == nullptr) return;
    if (status == napi_ok && work->status == SC_OK) {
        napi_value output = CreateBytes(env, work->output.data(), work->output.size());
        if (output != nullptr) static_cast<void>(napi_resolve_deferred(env, work->deferred, output));
        else RejectAsync(env, work->deferred, "async secure video seal result allocation failed");
    } else {
        RejectAsync(env, work->deferred, "async secure video seal failed");
    }
    static_cast<void>(napi_delete_async_work(env, work->work));
    static_cast<void>(napi_delete_reference(env, work->ownerRef));
    std::fill(work->fields.begin(), work->fields.end(), 0);
    std::fill(work->payload.begin(), work->payload.end(), 0);
    std::fill(work->output.begin(), work->output.end(), 0);
    delete work;
}

napi_value SealVideoAsync(napi_env env, napi_callback_info info) {
    std::size_t argc = 3;
    napi_value args[3] = {nullptr, nullptr, nullptr};
    std::array<std::uint32_t, 8> fields{};
    const std::uint8_t* payload = nullptr;
    std::size_t length = 0;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 3) {
        return Throw(env, "async secure video seal requires handle fields payload");
    }
    auto* owner = ReadOwner(env, args[0]);
    if (owner == nullptr || !ReadFields(env, args[1], &fields) ||
        !ReadBytes(env, args[2], &payload, &length, 16 * 1024 * 1024 - 24) ||
        fields[0] != 2 || fields[1] > 1 || fields[2] > 1 || fields[3] == 0 ||
        fields[5] == 0 || (static_cast<std::uint64_t>(fields[6]) |
        (static_cast<std::uint64_t>(fields[7]) << 32)) == 0) {
        return Throw(env, "invalid async secure video seal input");
    }
    auto* work = new (std::nothrow) AsyncVideoSeal();
    if (work == nullptr) return Throw(env, "async secure video seal allocation failed");
    work->owner = owner; work->fields = fields;
    try { work->payload.assign(payload, payload + length); } catch (const std::bad_alloc&) {
        delete work; return Throw(env, "async secure video payload allocation failed");
    }
    napi_value promise = nullptr;
    if (napi_create_promise(env, &work->deferred, &promise) != napi_ok ||
        napi_create_reference(env, args[0], 1, &work->ownerRef) != napi_ok) {
        delete work; return Throw(env, "async secure video promise setup failed");
    }
    napi_value name = nullptr;
    if (napi_create_string_utf8(env, "scSourceVideoSeal", NAPI_AUTO_LENGTH, &name) != napi_ok ||
        napi_create_async_work(env, nullptr, name, &ExecuteAsyncVideoSeal,
                               &CompleteAsyncVideoSeal, work, &work->work) != napi_ok ||
        napi_queue_async_work(env, work->work) != napi_ok) {
        if (work->work != nullptr) static_cast<void>(napi_delete_async_work(env, work->work));
        static_cast<void>(napi_delete_reference(env, work->ownerRef));
        delete work; return Throw(env, "async secure video work setup failed");
    }
    return promise;
}

} // namespace

namespace superconnect {

void RegisterSourceVideoSealNapi(napi_env env, napi_value exports) {
    napi_property_descriptor descriptor = {
        "coreSecureConnectionSealVideoAsync", nullptr, SealVideoAsync,
        nullptr, nullptr, nullptr, napi_default, nullptr,
    };
    if (napi_define_properties(env, exports, 1, &descriptor) != napi_ok) {
        napi_throw_error(env, nullptr, "failed to register source video seal NAPI");
    }
}

} // namespace superconnect
