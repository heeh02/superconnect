#include "CommercialGrantNapi.h"

#include "superconnect_commercial.h"

#include <cmath>
#include <cstdint>
#include <cstring>
#include <string>
#include <utility>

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
    void* base = nullptr;
    std::size_t buffer_length = 0;
    if (napi_get_arraybuffer_info(env, buffer, &base, &buffer_length) != napi_ok ||
        offset > buffer_length || length > buffer_length - offset ||
        (length != 0 && (data == nullptr || base == nullptr ||
            static_cast<uint8_t*>(data) != static_cast<uint8_t*>(base) + offset))) {
        return false;
    }
    output->data = length == 0 ? nullptr : static_cast<const uint8_t*>(data);
    output->size = length;
    return true;
}

bool ReadString(napi_env env, napi_value input, std::size_t maximum, std::string* output) {
    if (output == nullptr) return false;
    std::size_t length = 0;
    if (napi_get_value_string_utf8(env, input, nullptr, 0, &length) != napi_ok ||
        length == 0 || length > maximum) {
        return false;
    }
    std::string value(length + 1, '\0');
    std::size_t written = 0;
    if (napi_get_value_string_utf8(env, input, value.data(), value.size(), &written) != napi_ok ||
        written != length) {
        SecureZero(value.data(), value.size());
        return false;
    }
    value.resize(length);
    *output = std::move(value);
    return true;
}

bool ReadSafeUint64(napi_env env, napi_value input, uint64_t* output) {
    double raw = 0;
    if (output == nullptr || napi_get_value_double(env, input, &raw) != napi_ok ||
        !std::isfinite(raw) || std::floor(raw) != raw || raw < 0 || raw > 9007199254740991.0) {
        return false;
    }
    *output = static_cast<uint64_t>(raw);
    return true;
}

bool SetUint32(napi_env env, napi_value object, const char* name, uint32_t raw) {
    napi_value value = nullptr;
    return napi_create_uint32(env, raw, &value) == napi_ok &&
        napi_set_named_property(env, object, name, value) == napi_ok;
}

bool SetUint64(napi_env env, napi_value object, const char* name, uint64_t raw) {
    if (raw > 9007199254740991ULL) return false;
    napi_value value = nullptr;
    return napi_create_double(env, static_cast<double>(raw), &value) == napi_ok &&
        napi_set_named_property(env, object, name, value) == napi_ok;
}

napi_value CommercialVerifierAvailable(napi_env env, napi_callback_info) {
    const uint32_t status = sc_commercial_grant_verify_v1(
        nullptr, 0, nullptr, 0, nullptr, 0, nullptr, 0, nullptr, 0, 0, 0, nullptr);
    napi_value output = nullptr;
    return napi_get_boolean(env, status == SC_COMMERCIAL_STATUS_NULL_POINTER, &output) == napi_ok
        ? output : nullptr;
}

napi_value CommercialGrantVerify(napi_env env, napi_callback_info info) {
    std::size_t argc = 7;
    napi_value args[7] = {nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr};
    ByteView token;
    ByteView public_key;
    ByteView thumbprint;
    std::string issuer;
    std::string audience;
    uint64_t now = 0;
    uint64_t trusted = 0;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 7 ||
        !ReadBytes(env, args[0], &token) || token.size == 0 || token.size > 4096 ||
        !ReadBytes(env, args[1], &public_key) || public_key.size != 65 ||
        !ReadString(env, args[2], 256, &issuer) ||
        !ReadString(env, args[3], 128, &audience) ||
        !ReadBytes(env, args[4], &thumbprint) || thumbprint.size != 32 ||
        !ReadSafeUint64(env, args[5], &now) || !ReadSafeUint64(env, args[6], &trusted)) {
        if (!issuer.empty()) SecureZero(issuer.data(), issuer.size());
        if (!audience.empty()) SecureZero(audience.data(), audience.size());
        return Throw(env, "invalid SC-LICENSE-v1 verification input");
    }
    ScCommercialVerifiedGrantV1 verified{};
    const uint32_t status = sc_commercial_grant_verify_v1(
        token.data, token.size,
        public_key.data, public_key.size,
        reinterpret_cast<const uint8_t*>(issuer.data()), issuer.size(),
        reinterpret_cast<const uint8_t*>(audience.data()), audience.size(),
        thumbprint.data, thumbprint.size,
        now, trusted, &verified);
    SecureZero(issuer.data(), issuer.size());
    SecureZero(audience.data(), audience.size());
    napi_value output = nullptr;
    if (napi_create_object(env, &output) != napi_ok ||
        !SetUint32(env, output, "status", status) ||
        !SetUint32(env, output, "grant", verified.grant) ||
        !SetUint32(env, output, "validity", verified.validity) ||
        !SetUint64(env, output, "expiresAtUnixSeconds", verified.expires_at_unix_seconds) ||
        !SetUint64(env, output, "offlineGraceUntilUnixSeconds", verified.offline_grace_until_unix_seconds) ||
        !SetUint64(env, output, "grantVersion", verified.grant_version)) {
        SecureZero(&verified, sizeof(verified));
        return nullptr;
    }
    SecureZero(&verified, sizeof(verified));
    return output;
}

}  // namespace

void RegisterCommercialGrantNapi(napi_env env, napi_value exports) {
    napi_property_descriptor descriptors[] = {
        {"commercialVerifierAvailable", nullptr, CommercialVerifierAvailable,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"commercialGrantVerify", nullptr, CommercialGrantVerify,
         nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(descriptors) / sizeof(descriptors[0]), descriptors);
}
