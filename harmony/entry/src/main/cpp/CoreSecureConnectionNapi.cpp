#include "CoreSecureConnectionNapi.h"

#include "CoreSecureConnectionActiveBridge.h"
#include "CoreSecureConnectionOwner.h"
#include "superconnect_secure_connection.h"

#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <new>
#include <vector>

namespace {

void SecureZero(void* value, std::size_t length) {
    auto* bytes = static_cast<volatile std::uint8_t*>(value);
    for (std::size_t index = 0; index < length; ++index) bytes[index] = 0;
}

template<typename Value>
class ScopedZero final {
public:
    explicit ScopedZero(Value& value) : value_(&value) {}
    ~ScopedZero() { SecureZero(value_, sizeof(Value)); }
private:
    Value* value_;
};

using superconnect::napi::SecureConnectionOwner;

napi_value Throw(napi_env env, const char* message) {
    napi_throw_error(env, nullptr, message);
    return nullptr;
}

template<typename Value>
bool ReadExactBytes(napi_env env, napi_value input, Value* output) {
    napi_typedarray_type type;
    std::size_t length = 0;
    void* data = nullptr;
    napi_value buffer = nullptr;
    std::size_t offset = 0;
    if (output == nullptr ||
        napi_get_typedarray_info(env, input, &type, &length, &data, &buffer, &offset) != napi_ok ||
        type != napi_uint8_array || length != sizeof(Value) || data == nullptr) return false;
    void* base = nullptr;
    std::size_t capacity = 0;
    if (napi_get_arraybuffer_info(env, buffer, &base, &capacity) != napi_ok || base == nullptr ||
        offset > capacity || sizeof(Value) > capacity - offset ||
        data != static_cast<std::uint8_t*>(base) + offset) return false;
    std::memcpy(output, data, sizeof(Value));
    return true;
}

bool ReadBytes(napi_env env, napi_value input, const std::uint8_t** output,
               std::size_t* length, std::size_t maximum) {
    napi_typedarray_type type;
    void* data = nullptr;
    napi_value buffer = nullptr;
    std::size_t offset = 0;
    if (output == nullptr || length == nullptr ||
        napi_get_typedarray_info(env, input, &type, length, &data, &buffer, &offset) != napi_ok ||
        type != napi_uint8_array || *length > maximum || (*length != 0 && data == nullptr)) {
        return false;
    }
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

void FinalizeOwner(napi_env, void* data, void*) {
    delete static_cast<SecureConnectionOwner*>(data);
}

bool ReadExactU64(napi_env env, napi_value value, std::uint64_t* output) {
    double raw = 0;
    if (output == nullptr || napi_get_value_double(env, value, &raw) != napi_ok ||
        !std::isfinite(raw) || std::floor(raw) != raw || raw < 1 || raw > 9007199254740991.0) {
        return false;
    }
    *output = static_cast<std::uint64_t>(raw);
    return true;
}

napi_value DrainEffects(napi_env env, SecureConnectionOwner* owner) {
    if (owner == nullptr) return Throw(env, "invalid secure connection handle");
    const auto guard = owner->Lock();
    std::array<ScSecureConnectionEffectV1, SC_SECURE_CONNECTION_MAX_EFFECTS_V1> effects{};
    std::size_t count = 0;
    while (count < effects.size()) {
        auto& effect = effects[count];
        effect.struct_size = sizeof(effect);
        effect.api_version = SC_API_VERSION_V1;
        const ScStatus status = sc_secure_connection_pop_effect_v1(owner->Get(), &effect);
        if (status == SC_NO_FRAME) break;
        if (status != SC_OK) return Throw(env, "secure connection effect drain failed");
        ++count;
    }
    if (count == effects.size()) {
        ScSecureConnectionEffectV1 extra{};
        extra.struct_size = sizeof(extra);
        extra.api_version = SC_API_VERSION_V1;
        if (sc_secure_connection_pop_effect_v1(owner->Get(), &extra) != SC_NO_FRAME) {
            return Throw(env, "secure connection effect bound exceeded");
        }
    }
    return CreateBytes(env, effects.data(), count * sizeof(effects[0]));
}

napi_value CoreSecureConnectionAbiVersion(napi_env env, napi_callback_info info) {
    std::size_t argc = 0;
    if (napi_get_cb_info(env, info, &argc, nullptr, nullptr, nullptr) != napi_ok || argc != 0) {
        return Throw(env, "coreSecureConnectionAbiVersion takes no arguments");
    }
    napi_value output = nullptr;
    return napi_create_uint32(env, sc_harmony_secure_connection_active_marker_v1(), &output) == napi_ok
        ? output : nullptr;
}

napi_value CoreSecureConnectionNew(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    ScSecureConnectionConfigV1 config{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        !ReadExactBytes(env, args[0], &config)) return Throw(env, "invalid secure config");
    auto* owner = new (std::nothrow) SecureConnectionOwner(config);
    if (owner == nullptr || !owner->IsOpen()) {
        delete owner;
        return Throw(env, "secure connection creation failed");
    }
    napi_value output = nullptr;
    if (napi_create_external(env, owner, FinalizeOwner, nullptr, &output) != napi_ok) {
        delete owner;
        return nullptr;
    }
    return output;
}

napi_value CoreSecureConnectionApplySession(napi_env env, napi_callback_info info) {
    std::size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    ScSessionEventV1 event{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 2) {
        return Throw(env, "secure apply requires handle and event");
    }
    auto* owner = ReadOwner(env, args[0]);
    const auto guard = owner == nullptr ? std::unique_lock<std::recursive_mutex>() : owner->Lock();
    if (owner == nullptr || !ReadExactBytes(env, args[1], &event) ||
        sc_secure_connection_apply_session_v1(owner->Get(), &event) != SC_OK) {
        return Throw(env, "secure session apply failed");
    }
    return DrainEffects(env, owner);
}

napi_value CoreSecureConnectionObserveRecordVersion(napi_env env, napi_callback_info info) {
    std::size_t argc = 3;
    napi_value args[3] = {nullptr, nullptr, nullptr};
    std::uint64_t generation = 0;
    std::uint32_t version = 0;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 3) {
        return Throw(env, "record version requires handle generation version");
    }
    auto* owner = ReadOwner(env, args[0]);
    const auto guard = owner == nullptr ? std::unique_lock<std::recursive_mutex>() : owner->Lock();
    if (owner == nullptr || !ReadExactU64(env, args[1], &generation) ||
        napi_get_value_uint32(env, args[2], &version) != napi_ok || version > UINT16_MAX ||
        sc_secure_connection_observe_record_version_v1(
            owner->Get(), generation, static_cast<std::uint16_t>(version)) != SC_OK) {
        return Throw(env, "record version observation failed");
    }
    return DrainEffects(env, owner);
}

napi_value CoreSecureConnectionRecordMaterialPrepared(napi_env env, napi_callback_info info) {
    std::size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    ScSecureRecordMaterialV1 material{};
    ScopedZero material_zero(material);
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 2) {
        return Throw(env, "record material requires handle and record");
    }
    auto* owner = ReadOwner(env, args[0]);
    const auto guard = owner == nullptr ? std::unique_lock<std::recursive_mutex>() : owner->Lock();
    if (owner == nullptr || !ReadExactBytes(env, args[1], &material) ||
        sc_secure_connection_record_material_prepared_v1(owner->Get(), &material) != SC_OK) {
        return Throw(env, "record material completion failed");
    }
    return DrainEffects(env, owner);
}

napi_value CoreSecureConnectionRecordsActivated(napi_env env, napi_callback_info info) {
    std::size_t argc = 4;
    napi_value args[4] = {nullptr, nullptr, nullptr, nullptr};
    std::uint64_t generation = 0;
    std::uint64_t operation = 0;
    bool success = false;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 4) {
        return Throw(env, "record activation requires handle generation operation success");
    }
    auto* owner = ReadOwner(env, args[0]);
    const auto guard = owner == nullptr ? std::unique_lock<std::recursive_mutex>() : owner->Lock();
    if (owner == nullptr || !ReadExactU64(env, args[1], &generation) ||
        !ReadExactU64(env, args[2], &operation) ||
        napi_get_value_bool(env, args[3], &success) != napi_ok ||
        sc_secure_connection_records_activated_v1(
            owner->Get(), generation, operation, success ? 1 : 0) != SC_OK) {
        return Throw(env, "record activation completion failed");
    }
    return DrainEffects(env, owner);
}

napi_value CoreSecureConnectionSnapshot(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Throw(env, "secure snapshot requires handle");
    }
    auto* owner = ReadOwner(env, args[0]);
    if (owner == nullptr) return Throw(env, "invalid secure connection handle");
    const auto guard = owner->Lock();
    ScSecureConnectionSnapshotV1 snapshot{};
    snapshot.struct_size = sizeof(snapshot);
    snapshot.api_version = SC_API_VERSION_V1;
    return sc_secure_connection_snapshot_v1(owner->Get(), &snapshot) == SC_OK
        ? CreateBytes(env, &snapshot, sizeof(snapshot))
        : Throw(env, "secure snapshot failed");
}

napi_value CoreSecureConnectionSealFrame(napi_env env, napi_callback_info info) {
    std::size_t argc = 4;
    napi_value args[4] = {nullptr, nullptr, nullptr, nullptr};
    std::uint32_t channel = 0;
    std::uint32_t flags = 0;
    const std::uint8_t* input = nullptr;
    std::size_t length = 0;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 4) {
        return Throw(env, "secure seal requires handle channel flags payload");
    }
    auto* owner = ReadOwner(env, args[0]);
    const auto guard = owner == nullptr ? std::unique_lock<std::recursive_mutex>() : owner->Lock();
    if (owner == nullptr || napi_get_value_uint32(env, args[1], &channel) != napi_ok ||
        channel > UINT8_MAX || napi_get_value_uint32(env, args[2], &flags) != napi_ok ||
        flags > UINT8_MAX || !ReadBytes(env, args[3], &input, &length, 16 * 1024 * 1024)) {
        return Throw(env, "invalid secure seal input");
    }
    std::size_t needed = 0;
    if (sc_secure_connection_seal_frame_v1(owner->Get(), channel, flags, input, length,
            nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL || needed < 6) {
        return Throw(env, "secure seal length query failed");
    }
    std::vector<std::uint8_t> output(needed);
    if (sc_secure_connection_seal_frame_v1(owner->Get(), channel, flags, input, length,
            output.data(), output.size(), &needed) != SC_OK || needed != output.size()) {
        return Throw(env, "secure seal failed");
    }
    return CreateBytes(env, output.data(), output.size());
}

napi_value CoreSecureConnectionPush(napi_env env, napi_callback_info info) {
    std::size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    const std::uint8_t* input = nullptr;
    std::size_t length = 0;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 2) {
        return Throw(env, "secure push requires handle bytes");
    }
    auto* owner = ReadOwner(env, args[0]);
    const auto guard = owner == nullptr ? std::unique_lock<std::recursive_mutex>() : owner->Lock();
    if (owner == nullptr || !ReadBytes(env, args[1], &input, &length, 16 * 1024 * 1024 + 6) ||
        (owner->AwaitingAdvance() && length != 0) ||
        sc_secure_connection_push_v1(owner->Get(), input, length) != SC_OK) {
        return Throw(env, owner != nullptr && owner->AwaitingAdvance() && length != 0
            ? "secure push requires empty advance before new socket bytes"
            : "secure push rejected");
    }
    napi_value output = nullptr;
    if (napi_create_array(env, &output) != napi_ok) return nullptr;
    std::uint32_t index = 0;
    while (index < SC_SECURE_CONNECTION_MAX_INBOUND_FRAMES_V1) {
        ScSecureInboundViewV1 view{};
        view.struct_size = sizeof(view);
        view.api_version = SC_API_VERSION_V1;
        const ScStatus status = sc_secure_connection_next_inbound_v1(owner->Get(), &view);
        if (status == SC_NO_FRAME) {
            // No frame means the barrier is clear. This also covers a partial
            // frame that needs more bytes from the next socket callback.
            owner->ClearAwaitingAdvance();
            return output;
        }
        if (status != SC_OK) return Throw(env, "secure inbound view failed");
        napi_value frame = nullptr;
        napi_value channel = nullptr;
        napi_value flags = nullptr;
        napi_value payload = CreateBytes(env, view.payload, view.payload_length);
        napi_value control = nullptr;
        if (napi_create_object(env, &frame) != napi_ok || payload == nullptr ||
            napi_create_uint32(env, view.channel, &channel) != napi_ok ||
            napi_create_uint32(env, view.flags, &flags) != napi_ok ||
            napi_get_null(env, &control) != napi_ok) {
            (void)sc_secure_connection_consume_inbound_v1(owner->Get(), view.generation);
            return nullptr;
        }
        if (view.control_present != 0) {
            control = CreateBytes(env, &view.control, sizeof(view.control));
            if (control == nullptr) {
                (void)sc_secure_connection_consume_inbound_v1(owner->Get(), view.generation);
                return nullptr;
            }
        }
        const bool properties_ok =
            napi_set_named_property(env, frame, "channel", channel) == napi_ok &&
            napi_set_named_property(env, frame, "flags", flags) == napi_ok &&
            napi_set_named_property(env, frame, "payload", payload) == napi_ok &&
            napi_set_named_property(env, frame, "control", control) == napi_ok;
        const ScStatus consume =
            sc_secure_connection_consume_inbound_v1(owner->Get(), view.generation);
        if (!properties_ok || consume != SC_OK ||
            napi_set_element(env, output, index++, frame) != napi_ok) return nullptr;
        // Exactly one frame is exposed. The next call must be push(NULL, 0)
        // after the caller has routed this frame and completed its effects.
        owner->MarkAwaitingAdvance();
        ScSecureInboundViewV1 extra{};
        extra.struct_size = sizeof(extra);
        extra.api_version = SC_API_VERSION_V1;
        const ScStatus extra_status = sc_secure_connection_next_inbound_v1(owner->Get(), &extra);
        if (extra_status == SC_OK) {
            // A future Core that violates the one-frame contract must never
            // be silently truncated at this platform boundary.
            (void)sc_secure_connection_consume_inbound_v1(owner->Get(), extra.generation);
            owner->Close();
            return Throw(env, "secure inbound frame bound exceeded");
        }
        if (extra_status != SC_NO_FRAME) {
            owner->Close();
            return Throw(env, "secure inbound overflow check failed");
        }
        return output;
    }
    return Throw(env, "secure inbound frame bound exceeded");
}

napi_value CoreSecureConnectionDrainEffects(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Throw(env, "secure effect drain requires handle");
    }
    return DrainEffects(env, ReadOwner(env, args[0]));
}

napi_value CoreSecureConnectionFree(napi_env env, napi_callback_info info) {
    std::size_t argc = 1;
    napi_value args[1] = {nullptr};
    void* raw = nullptr;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1 ||
        napi_get_value_external(env, args[0], &raw) != napi_ok || raw == nullptr) {
        return Throw(env, "invalid secure connection handle");
    }
    static_cast<SecureConnectionOwner*>(raw)->Close();
    napi_value output = nullptr;
    return napi_get_undefined(env, &output) == napi_ok ? output : nullptr;
}

} // namespace

void RegisterCoreSecureConnectionNapi(napi_env env, napi_value exports) {
    napi_property_descriptor descriptors[] = {
        {"coreSecureConnectionAbiVersion", nullptr, CoreSecureConnectionAbiVersion,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreSecureConnectionNew", nullptr, CoreSecureConnectionNew,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreSecureConnectionApplySession", nullptr, CoreSecureConnectionApplySession,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreSecureConnectionObserveRecordVersion", nullptr,
         CoreSecureConnectionObserveRecordVersion, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreSecureConnectionRecordMaterialPrepared", nullptr,
         CoreSecureConnectionRecordMaterialPrepared, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreSecureConnectionRecordsActivated", nullptr, CoreSecureConnectionRecordsActivated,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreSecureConnectionSnapshot", nullptr, CoreSecureConnectionSnapshot,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreSecureConnectionSealFrame", nullptr, CoreSecureConnectionSealFrame,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreSecureConnectionPush", nullptr, CoreSecureConnectionPush,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreSecureConnectionDrainEffects", nullptr, CoreSecureConnectionDrainEffects,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreSecureConnectionFree", nullptr, CoreSecureConnectionFree,
         nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    if (napi_define_properties(env, exports, sizeof(descriptors) / sizeof(descriptors[0]),
                               descriptors) != napi_ok) {
        napi_throw_error(env, nullptr, "failed to register secure connection NAPI");
    }
}
