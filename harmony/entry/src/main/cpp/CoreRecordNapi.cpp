#include "CoreRecordNapi.h"

#include "superconnect_core.h"
#include "superconnect_record_v1.h"

#include <array>
#include <cstdint>
#include <cstring>
#include <new>
#include <string>

namespace {

struct ByteView {
    const uint8_t* data = nullptr;
    std::size_t size = 0;
};

void SecureZero(void* pointer, std::size_t length) {
    auto* bytes = static_cast<volatile uint8_t*>(pointer);
    while (length-- != 0) *bytes++ = 0;
}

napi_value Throw(napi_env env, const char* message) {
    napi_throw_error(env, nullptr, message);
    return nullptr;
}

bool ReadBytes(napi_env env, napi_value input, ByteView* output) {
    if (output == nullptr) return false;
    napi_typedarray_type type;
    std::size_t length = 0;
    void* data = nullptr;
    napi_value buffer = nullptr;
    std::size_t offset = 0;
    if (napi_get_typedarray_info(env, input, &type, &length, &data, &buffer, &offset) != napi_ok ||
        type != napi_uint8_array) {
        return false;
    }
    void* buffer_data = nullptr;
    std::size_t buffer_length = 0;
    if (napi_get_arraybuffer_info(env, buffer, &buffer_data, &buffer_length) != napi_ok ||
        offset > buffer_length || length > buffer_length - offset ||
        (length != 0 && (data == nullptr || buffer_data == nullptr ||
            static_cast<uint8_t*>(data) != static_cast<uint8_t*>(buffer_data) + offset))) {
        return false;
    }
    output->data = length == 0 ? nullptr : static_cast<const uint8_t*>(data);
    output->size = length;
    return true;
}

template<typename Value>
bool ReadExactBytes(napi_env env, napi_value input, Value* output) {
    ByteView view;
    if (output == nullptr || !ReadBytes(env, input, &view) || view.size != sizeof(Value)) {
        return false;
    }
    std::memcpy(output, view.data, sizeof(Value));
    return true;
}

bool ReadU8(napi_env env, napi_value input, uint8_t* output) {
    uint32_t value = 0;
    if (output == nullptr || napi_get_value_uint32(env, input, &value) != napi_ok || value > 255) {
        return false;
    }
    *output = static_cast<uint8_t>(value);
    return true;
}

bool ReadPeerId(napi_env env, napi_value input, uint8_t* output, uint32_t* length) {
    if (output == nullptr || length == nullptr) return false;
    std::size_t size = 0;
    if (napi_get_value_string_utf8(env, input, nullptr, 0, &size) != napi_ok ||
        size == 0 || size > SC_RECORD_MAX_PEER_ID_BYTES) {
        return false;
    }
    std::array<char, SC_RECORD_MAX_PEER_ID_BYTES + 1> bytes{};
    std::size_t written = 0;
    if (napi_get_value_string_utf8(env, input, bytes.data(), bytes.size(), &written) != napi_ok ||
        written != size) {
        return false;
    }
    std::memcpy(output, bytes.data(), size);
    *length = static_cast<uint32_t>(size);
    return true;
}

napi_value CreateBytes(napi_env env, std::size_t length, void** destination) {
    napi_value buffer = nullptr;
    void* bytes = nullptr;
    napi_value output = nullptr;
    const std::size_t storage_length = length == 0 ? 1 : length;
    if (destination == nullptr ||
        napi_create_arraybuffer(env, storage_length, &bytes, &buffer) != napi_ok ||
        bytes == nullptr ||
        napi_create_typedarray(env, napi_uint8_array, length, buffer, 0, &output) != napi_ok) {
        return nullptr;
    }
    *destination = bytes;
    return output;
}

class SealerOwner final {
public:
    explicit SealerOwner(const ScRecordConfigV1& config) {
        if (sc_record_sealer_new_v1(&config, &value_) != SC_OK) value_ = nullptr;
    }
    ~SealerOwner() { Close(); }
    bool IsOpen() const { return value_ != nullptr; }
    ScRecordSealerV1* Get() const { return value_; }
    void Close() {
        if (value_ != nullptr) {
            (void)sc_record_sealer_free_v1(value_);
            value_ = nullptr;
        }
    }
private:
    ScRecordSealerV1* value_ = nullptr;
};

class OpenerOwner final {
public:
    explicit OpenerOwner(const ScRecordConfigV1& config) {
        if (sc_record_opener_new_v1(&config, &value_) != SC_OK) value_ = nullptr;
    }
    ~OpenerOwner() { Close(); }
    bool IsOpen() const { return value_ != nullptr; }
    ScRecordOpenerV1* Get() const { return value_; }
    void Close() {
        if (value_ != nullptr) {
            (void)sc_record_opener_free_v1(value_);
            value_ = nullptr;
        }
    }
private:
    ScRecordOpenerV1* value_ = nullptr;
};

template<typename Owner>
Owner* ReadOwner(napi_env env, napi_value input) {
    void* value = nullptr;
    if (napi_get_value_external(env, input, &value) != napi_ok || value == nullptr) return nullptr;
    auto* owner = static_cast<Owner*>(value);
    return owner->IsOpen() ? owner : nullptr;
}

template<typename Owner>
void FinalizeOwner(napi_env, void* data, void*) {
    delete static_cast<Owner*>(data);
}

napi_value CoreRecordContextDerive(napi_env env, napi_callback_info info) {
    std::size_t argc = 4;
    napi_value args[4] = {nullptr, nullptr, nullptr, nullptr};
    ScRecordContextRequestV1 request{};
    request.struct_size = sizeof(request);
    request.api_version = SC_API_VERSION_V1;
    ByteView responder_challenge;
    ByteView initiator_challenge;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 4 ||
        !ReadPeerId(env, args[0], request.initiator_peer_id, &request.initiator_peer_id_length) ||
        !ReadPeerId(env, args[1], request.responder_peer_id, &request.responder_peer_id_length) ||
        !ReadBytes(env, args[2], &responder_challenge) ||
        responder_challenge.size != SC_RECORD_CHALLENGE_BYTES ||
        !ReadBytes(env, args[3], &initiator_challenge) ||
        initiator_challenge.size != SC_RECORD_CHALLENGE_BYTES) {
        return Throw(env, "invalid SC-RECORD-v1 transcript");
    }
    std::memcpy(request.responder_challenge, responder_challenge.data, responder_challenge.size);
    std::memcpy(request.initiator_challenge, initiator_challenge.data, initiator_challenge.size);
    ScRecordContextV1 context{};
    context.struct_size = sizeof(context);
    context.api_version = SC_API_VERSION_V1;
    const ScStatus status = sc_record_context_derive_v1(&request, &context);
    SecureZero(&request, sizeof(request));
    if (status != SC_OK) return Throw(env, "SC-RECORD-v1 context derivation failed");
    void* destination = nullptr;
    napi_value output = CreateBytes(env, sizeof(context), &destination);
    if (output == nullptr || destination == nullptr) return nullptr;
    std::memcpy(destination, &context, sizeof(context));
    SecureZero(&context, sizeof(context));
    return output;
}

napi_value CoreRecordAbiVersion(napi_env env, napi_callback_info) {
    napi_value output = nullptr;
    return napi_create_uint32(env, sc_harmony_authenticated_records_active_marker_v1(), &output) ==
            napi_ok
        ? output : nullptr;
}

template<typename Owner>
napi_value NewOwner(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScRecordConfigV1 config{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadExactBytes(env, args[0], &config)) {
        return Throw(env, "invalid SC-RECORD-v1 configuration");
    }
    auto* owner = new (std::nothrow) Owner(config);
    SecureZero(&config, sizeof(config));
    if (owner == nullptr || !owner->IsOpen()) {
        delete owner;
        return Throw(env, "SC-RECORD-v1 handle creation failed");
    }
    napi_value output = nullptr;
    if (napi_create_external(env, owner, FinalizeOwner<Owner>, nullptr, &output) != napi_ok) {
        delete owner;
        return nullptr;
    }
    return output;
}

napi_value CoreRecordSealerNew(napi_env env, napi_callback_info info) {
    return NewOwner<SealerOwner>(env, info);
}

napi_value CoreRecordOpenerNew(napi_env env, napi_callback_info info) {
    return NewOwner<OpenerOwner>(env, info);
}

napi_value CoreRecordSeal(napi_env env, napi_callback_info info) {
    std::size_t argc = 4;
    napi_value args[4] = {nullptr, nullptr, nullptr, nullptr};
    uint8_t record_type = 0;
    uint8_t flags = 0;
    ByteView plaintext;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 4) {
        return Throw(env, "coreRecordSeal requires handle, type, flags, and bytes");
    }
    SealerOwner* owner = ReadOwner<SealerOwner>(env, args[0]);
    if (owner == nullptr || !ReadU8(env, args[1], &record_type) ||
        !ReadU8(env, args[2], &flags) || !ReadBytes(env, args[3], &plaintext)) {
        return Throw(env, "invalid SC-RECORD-v1 seal input");
    }
    std::size_t needed = 0;
    if (sc_record_seal_v1(owner->Get(), record_type, flags, plaintext.data, plaintext.size,
            nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL) {
        return Throw(env, "SC-RECORD-v1 seal size query failed");
    }
    void* destination = nullptr;
    napi_value output = CreateBytes(env, needed, &destination);
    if (output == nullptr || destination == nullptr) return nullptr;
    std::size_t written = needed;
    if (sc_record_seal_v1(owner->Get(), record_type, flags, plaintext.data, plaintext.size,
            static_cast<uint8_t*>(destination), needed, &written) != SC_OK || written != needed) {
        SecureZero(destination, needed);
        return Throw(env, "SC-RECORD-v1 seal failed");
    }
    return output;
}

napi_value CoreRecordOpen(napi_env env, napi_callback_info info) {
    std::size_t argc = 3;
    napi_value args[3] = {nullptr, nullptr, nullptr};
    uint8_t expected_type = 0;
    ByteView record;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 3) {
        return Throw(env, "coreRecordOpen requires handle, type, and record");
    }
    OpenerOwner* owner = ReadOwner<OpenerOwner>(env, args[0]);
    if (owner == nullptr || !ReadU8(env, args[1], &expected_type) ||
        !ReadBytes(env, args[2], &record)) {
        return Throw(env, "invalid SC-RECORD-v1 open input");
    }
    uint8_t flags = 0;
    std::size_t needed = 0;
    if (sc_record_open_v1(owner->Get(), expected_type, record.data, record.size, &flags,
            nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL) {
        return Throw(env, "SC-RECORD-v1 open size query failed");
    }
    void* destination = nullptr;
    napi_value bytes = CreateBytes(env, needed, &destination);
    if (bytes == nullptr || (needed != 0 && destination == nullptr)) return nullptr;
    std::size_t written = needed;
    if (sc_record_open_v1(owner->Get(), expected_type, record.data, record.size, &flags,
            static_cast<uint8_t*>(destination), needed, &written) != SC_OK || written != needed) {
        SecureZero(destination, needed);
        return Throw(env, "SC-RECORD-v1 open failed");
    }
    napi_value output = nullptr;
    napi_value flags_value = nullptr;
    if (napi_create_object(env, &output) != napi_ok ||
        napi_create_uint32(env, flags, &flags_value) != napi_ok ||
        napi_set_named_property(env, output, "flags", flags_value) != napi_ok ||
        napi_set_named_property(env, output, "payload", bytes) != napi_ok) {
        SecureZero(destination, needed);
        return nullptr;
    }
    return output;
}

template<typename Owner>
napi_value FreeOwner(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    void* value = nullptr;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        napi_get_value_external(env, args[0], &value) != napi_ok || value == nullptr) {
        return Throw(env, "invalid SC-RECORD-v1 handle");
    }
    static_cast<Owner*>(value)->Close();
    napi_value output = nullptr;
    return napi_get_undefined(env, &output) == napi_ok ? output : nullptr;
}

napi_value CoreRecordSealerFree(napi_env env, napi_callback_info info) {
    return FreeOwner<SealerOwner>(env, info);
}

napi_value CoreRecordOpenerFree(napi_env env, napi_callback_info info) {
    return FreeOwner<OpenerOwner>(env, info);
}

} // namespace

extern "C" uint32_t sc_harmony_authenticated_records_active_marker_v1(void) {
    return sc_core_abi_version_v1();
}

void RegisterCoreRecordNapi(napi_env env, napi_value exports) {
    napi_property_descriptor descriptors[] = {
        {"coreRecordAbiVersion", nullptr, CoreRecordAbiVersion, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreRecordContextDerive", nullptr, CoreRecordContextDerive, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreRecordSealerNew", nullptr, CoreRecordSealerNew, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreRecordOpenerNew", nullptr, CoreRecordOpenerNew, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreRecordSeal", nullptr, CoreRecordSeal, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreRecordOpen", nullptr, CoreRecordOpen, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreRecordSealerFree", nullptr, CoreRecordSealerFree, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"coreRecordOpenerFree", nullptr, CoreRecordOpenerFree, nullptr, nullptr, nullptr,
         napi_default, nullptr},
    };
    if (napi_define_properties(env, exports, sizeof(descriptors) / sizeof(descriptors[0]),
                               descriptors) != napi_ok) {
        napi_throw_error(env, nullptr, "failed to register SC-RECORD-v1 NAPI");
    }
}
