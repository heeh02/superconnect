#include "CoreAdmissionNapi.h"

#include "CoreAdmissionActiveBridge.h"

#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <iterator>
#include <new>

namespace {

using superconnect::admission::AdmissionOwner;
using superconnect::admission::EffectBatch;

constexpr std::size_t kEffectWords = 8;

napi_value Throw(napi_env env, const char* message) {
    napi_throw_error(env, nullptr, message);
    return nullptr;
}

bool ReadUint32(napi_env env, napi_value value, uint32_t* output) {
    double raw = 0;
    if (output == nullptr || napi_get_value_double(env, value, &raw) != napi_ok ||
        !std::isfinite(raw) || std::floor(raw) != raw || raw < 0 ||
        raw > UINT32_MAX) {
        return false;
    }
    *output = static_cast<uint32_t>(raw);
    return true;
}

bool CreateUint32Array(napi_env env, const uint32_t* words, std::size_t length,
                       napi_value* output) {
    if (output == nullptr || (length != 0 && words == nullptr)) return false;
    const std::size_t bytes = length * sizeof(uint32_t);
    napi_value buffer = nullptr;
    void* destination = nullptr;
    if (napi_create_arraybuffer(env, bytes, &destination, &buffer) != napi_ok ||
        (bytes != 0 && destination == nullptr)) {
        return false;
    }
    if (bytes != 0) std::memcpy(destination, words, bytes);
    return napi_create_typedarray(env, napi_uint32_array, length, buffer, 0,
                                  output) == napi_ok;
}

AdmissionOwner* ReadOwner(napi_env env, napi_value value) {
    void* raw = nullptr;
    if (napi_get_value_external(env, value, &raw) != napi_ok || raw == nullptr) {
        return nullptr;
    }
    auto* owner = static_cast<AdmissionOwner*>(raw);
    return owner->IsOpen() ? owner : nullptr;
}

void FinalizeOwner(napi_env /*env*/, void* data, void* /*hint*/) {
    delete static_cast<AdmissionOwner*>(data);
}

napi_value CoreAdmissionNew(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    uint32_t maxPending = 0;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok ||
        argc != 1 || !ReadUint32(env, args[0], &maxPending)) {
        return Throw(env, "coreAdmissionNew requires maxPending");
    }
    auto* owner = new (std::nothrow) AdmissionOwner(maxPending);
    if (owner == nullptr || !owner->IsOpen()) {
        delete owner;
        return Throw(env, "Rust admission creation failed");
    }
    napi_value output = nullptr;
    if (napi_create_external(env, owner, FinalizeOwner, nullptr, &output) !=
        napi_ok) {
        delete owner;
        return nullptr;
    }
    return output;
}

napi_value CoreAdmissionApply(napi_env env, napi_callback_info info) {
    size_t argc = 6;
    napi_value args[6] = {nullptr, nullptr, nullptr, nullptr, nullptr, nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok ||
        argc != 6) {
        return Throw(env, "coreAdmissionApply requires handle and five u32 fields");
    }
    AdmissionOwner* owner = ReadOwner(env, args[0]);
    uint32_t kind = 0;
    uint32_t ownerLow = 0;
    uint32_t ownerHigh = 0;
    uint32_t tokenLow = 0;
    uint32_t tokenHigh = 0;
    if (owner == nullptr || !ReadUint32(env, args[1], &kind) ||
        !ReadUint32(env, args[2], &ownerLow) ||
        !ReadUint32(env, args[3], &ownerHigh) ||
        !ReadUint32(env, args[4], &tokenLow) ||
        !ReadUint32(env, args[5], &tokenHigh)) {
        return Throw(env, "invalid core admission event");
    }
    const uint64_t ownerId = static_cast<uint64_t>(ownerLow) |
        (static_cast<uint64_t>(ownerHigh) << 32U);
    const uint64_t token = static_cast<uint64_t>(tokenLow) |
        (static_cast<uint64_t>(tokenHigh) << 32U);
    EffectBatch effects;
    const ScStatus status = owner->Apply(kind, ownerId, token, &effects);
    if (status != SC_OK) return Throw(env, "Rust admission apply failed");

    std::array<uint32_t, superconnect::admission::kMaxEffects * kEffectWords>
        words{};
    for (std::size_t index = 0; index < effects.count; ++index) {
        const auto& effect = effects.values[index];
        const std::size_t offset = index * kEffectWords;
        words[offset] = effect.kind;
        words[offset + 1] = effect.timer_kind;
        words[offset + 2] = static_cast<uint32_t>(effect.owner);
        words[offset + 3] = static_cast<uint32_t>(effect.owner >> 32U);
        words[offset + 4] = static_cast<uint32_t>(effect.token);
        words[offset + 5] = static_cast<uint32_t>(effect.token >> 32U);
        words[offset + 6] = static_cast<uint32_t>(effect.timeout_ms);
        words[offset + 7] = static_cast<uint32_t>(effect.timeout_ms >> 32U);
    }
    napi_value output = nullptr;
    return CreateUint32Array(env, words.data(), effects.count * kEffectWords,
                             &output)
        ? output
        : nullptr;
}

napi_value CoreAdmissionSnapshot(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok ||
        argc != 1) {
        return Throw(env, "coreAdmissionSnapshot requires a handle");
    }
    AdmissionOwner* owner = ReadOwner(env, args[0]);
    ScAdmissionSnapshotV1 snapshot{};
    if (owner == nullptr || owner->Snapshot(&snapshot) != SC_OK) {
        return Throw(env, "Rust admission snapshot failed");
    }
    const uint32_t words[] = {
        static_cast<uint32_t>(snapshot.active_owner),
        static_cast<uint32_t>(snapshot.active_owner >> 32U),
        snapshot.pending_count,
        snapshot.max_pending,
    };
    napi_value output = nullptr;
    return CreateUint32Array(env, words, std::size(words), &output) ? output
                                                                   : nullptr;
}

napi_value CoreAdmissionFree(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok ||
        argc != 1) {
        return Throw(env, "coreAdmissionFree requires a handle");
    }
    void* raw = nullptr;
    if (napi_get_value_external(env, args[0], &raw) != napi_ok || raw == nullptr) {
        return Throw(env, "invalid core admission handle");
    }
    static_cast<AdmissionOwner*>(raw)->Close();
    napi_value output = nullptr;
    napi_get_undefined(env, &output);
    return output;
}

} // namespace

void RegisterCoreAdmissionNapi(napi_env env, napi_value exports) {
    napi_property_descriptor descriptors[] = {
        {"coreAdmissionNew", nullptr, CoreAdmissionNew, nullptr, nullptr,
         nullptr, napi_default, nullptr},
        {"coreAdmissionApply", nullptr, CoreAdmissionApply, nullptr, nullptr,
         nullptr, napi_default, nullptr},
        {"coreAdmissionSnapshot", nullptr, CoreAdmissionSnapshot, nullptr,
         nullptr, nullptr, napi_default, nullptr},
        {"coreAdmissionFree", nullptr, CoreAdmissionFree, nullptr, nullptr,
         nullptr, napi_default, nullptr},
    };
    if (napi_define_properties(env, exports,
                               sizeof(descriptors) / sizeof(descriptors[0]),
                               descriptors) != napi_ok) {
        napi_throw_error(env, nullptr, "failed to register Rust admission NAPI");
    }
}
