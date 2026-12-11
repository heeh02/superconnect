#include "CoreAuthNapi.h"

#include "CoreAuthActiveBridge.h"

#include <array>
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

namespace {

napi_value ThrowAuth(napi_env env) {
    napi_throw_error(env, nullptr, "authentication operation failed");
    return nullptr;
}

napi_value Bool(napi_env env, bool value) {
    napi_value output = nullptr;
    return napi_get_boolean(env, value, &output) == napi_ok ? output : nullptr;
}

napi_value Null(napi_env env) {
    napi_value output = nullptr;
    return napi_get_null(env, &output) == napi_ok ? output : nullptr;
}

bool ReadView(napi_env env, napi_value value, const uint8_t** bytes, size_t* length) {
    napi_typedarray_type type; void* data = nullptr; napi_value buffer = nullptr; size_t offset = 0;
    if (bytes == nullptr || length == nullptr ||
        napi_get_typedarray_info(env, value, &type, length, &data, &buffer, &offset) != napi_ok ||
        type != napi_uint8_array || (data == nullptr && *length != 0)) return false;
    void* buffer_data = nullptr; size_t buffer_length = 0;
    if (napi_get_arraybuffer_info(env, buffer, &buffer_data, &buffer_length) != napi_ok ||
        (buffer_data == nullptr && buffer_length != 0) || offset > buffer_length ||
        *length > buffer_length - offset || (*length != 0 && static_cast<uint8_t*>(data) !=
            static_cast<uint8_t*>(buffer_data) + offset)) return false;
    *bytes = static_cast<const uint8_t*>(data); return true;
}

napi_value CreateView(napi_env env, const void* bytes, size_t length) {
    napi_value buffer = nullptr; void* destination = nullptr; napi_value output = nullptr;
    if (napi_create_arraybuffer(env, length, &destination, &buffer) != napi_ok ||
        (length != 0 && destination == nullptr)) return nullptr;
    if (length != 0) std::memcpy(destination, bytes, length);
    if (napi_create_typedarray(env, napi_uint8_array, length, buffer, 0, &output) != napi_ok) {
        if (length != 0) superconnect::auth::SecureZero(destination, length);
        return nullptr;
    }
    return output;
}

bool ReadPeerId(napi_env env, napi_value value, std::string* output) {
    if (output == nullptr) return false;
    size_t length = 0;
    if (napi_get_value_string_utf8(env, value, nullptr, 0, &length) != napi_ok ||
        length == 0 || length > SC_AUTH_MAX_PEER_ID_BYTES) {
        return false;
    }
    std::array<char, SC_AUTH_MAX_PEER_ID_BYTES + 1> bytes = {};
    size_t written = 0;
    if (napi_get_value_string_utf8(env, value, bytes.data(), length + 1, &written) != napi_ok ||
        written != length) {
        return false;
    }
    output->assign(bytes.data(), written);
    return true;
}

template<size_t Size>
bool ReadBytes(napi_env env, napi_value value, std::array<uint8_t, Size>* output) {
    if (output == nullptr) return false;
    napi_typedarray_type type;
    size_t length = 0;
    void* data = nullptr;
    napi_value array_buffer = nullptr;
    size_t byte_offset = 0;
    if (napi_get_typedarray_info(env, value, &type, &length, &data, &array_buffer,
                                 &byte_offset) != napi_ok ||
        type != napi_uint8_array || length != Size || data == nullptr) {
        return false;
    }
    void* buffer_data = nullptr;
    size_t buffer_length = 0;
    if (napi_get_arraybuffer_info(env, array_buffer, &buffer_data, &buffer_length) != napi_ok ||
        buffer_data == nullptr || byte_offset > buffer_length || Size > buffer_length - byte_offset ||
        static_cast<uint8_t*>(data) != static_cast<uint8_t*>(buffer_data) + byte_offset) {
        return false;
    }
    std::memcpy(output->data(), data, Size);
    return true;
}

template<size_t Size>
napi_value CreateBytes(napi_env env, const std::array<uint8_t, Size>& bytes) {
    napi_value buffer = nullptr;
    void* destination = nullptr;
    napi_value output = nullptr;
    if (napi_create_arraybuffer(env, Size, &destination, &buffer) != napi_ok ||
        destination == nullptr) {
        return nullptr;
    }
    std::memcpy(destination, bytes.data(), Size);
    if (napi_create_typedarray(env, napi_uint8_array, Size, buffer, 0, &output) != napi_ok) {
        superconnect::auth::SecureZero(destination, Size);
        return nullptr;
    }
    return output;
}

template<typename Value>
class ScopedZero final {
public:
    explicit ScopedZero(Value& value) : value_(&value) {}
    ScopedZero(const ScopedZero&) = delete;
    ScopedZero& operator=(const ScopedZero&) = delete;
    ~ScopedZero() { superconnect::auth::SecureZero(value_, sizeof(Value)); }

private:
    Value* value_;
};

class ScopedVectorZero final {
public:
    explicit ScopedVectorZero(std::vector<uint8_t>& value) : value_(&value) {}
    ScopedVectorZero(const ScopedVectorZero&) = delete;
    ScopedVectorZero& operator=(const ScopedVectorZero&) = delete;
    ~ScopedVectorZero() {
        if (!value_->empty()) superconnect::auth::SecureZero(value_->data(), value_->size());
    }

private:
    std::vector<uint8_t>* value_;
};

napi_value CoreAuthAbiVersion(napi_env env, napi_callback_info info) {
    size_t argc = 0;
    if (napi_get_cb_info(env, info, &argc, nullptr, nullptr, nullptr) != napi_ok || argc != 0) {
        return ThrowAuth(env);
    }
    napi_value output = nullptr;
    return napi_create_uint32(env, sc_harmony_auth_active_marker_v1(), &output) == napi_ok
        ? output : nullptr;
}

napi_value CoreAuthWireEncode(napi_env env, napi_callback_info info) {
    size_t argc = 1; napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Null(env);
    }
    std::array<uint8_t, sizeof(ScAuthWireMessageV1)> raw{};
    ScopedZero raw_zero(raw);
    if (!ReadBytes(env, args[0], &raw)) return Null(env);
    ScAuthWireMessageV1 value{};
    ScopedZero value_zero(value);
    std::memcpy(&value, raw.data(), sizeof(value));
    size_t needed = 0;
    if (sc_auth_wire_encode_v1(&value, nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL || needed == 0) {
        return Null(env);
    }
    std::vector<uint8_t> output(needed);
    ScopedVectorZero output_zero(output);
    const size_t capacity = needed;
    if (sc_auth_wire_encode_v1(&value, output.data(), output.size(), &needed) != SC_OK ||
        needed != capacity) return Null(env);
    return CreateView(env, output.data(), output.size());
}

napi_value CoreAuthWireDecode(napi_env env, napi_callback_info info) {
    size_t argc = 1; napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Null(env);
    }
    const uint8_t* bytes = nullptr; size_t length = 0;
    if (!ReadView(env, args[0], &bytes, &length)) return Null(env);
    ScAuthWireMessageV1 value{};
    ScopedZero value_zero(value);
    value.struct_size = sizeof(value); value.api_version = SC_API_VERSION_V1;
    if (sc_auth_wire_decode_v1(bytes, length, &value) != SC_OK) return Null(env);
    return CreateView(env, &value, sizeof(value));
}

napi_value CoreAuthValidatePeerId(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return Bool(env, false);
    }
    std::string peer_id;
    return Bool(env, ReadPeerId(env, args[0], &peer_id) &&
        superconnect::auth::ValidatePeerId(peer_id) == SC_OK);
}

napi_value CoreAuthCreateProof(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value args[4] = {nullptr, nullptr, nullptr, nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 4) {
        return ThrowAuth(env);
    }
    superconnect::auth::PairSecret secret = {};
    ScopedZero secret_zero(secret);
    superconnect::auth::AuthNonce nonce = {};
    ScopedZero nonce_zero(nonce);
    std::string prover_id;
    std::string verifier_id;
    if (!ReadBytes(env, args[0], &secret) || !ReadPeerId(env, args[1], &prover_id) ||
        !ReadPeerId(env, args[2], &verifier_id) || !ReadBytes(env, args[3], &nonce)) {
        return ThrowAuth(env);
    }
    superconnect::auth::AuthProof proof = {};
    ScopedZero proof_zero(proof);
    if (superconnect::auth::CreateProof(
            secret, prover_id, verifier_id, nonce, &proof) != SC_OK) {
        return ThrowAuth(env);
    }
    return CreateBytes(env, proof);
}

napi_value CoreAuthVerifyProof(napi_env env, napi_callback_info info) {
    size_t argc = 5;
    napi_value args[5] = {nullptr, nullptr, nullptr, nullptr, nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 5) {
        return ThrowAuth(env);
    }
    superconnect::auth::AuthProof proof = {};
    ScopedZero proof_zero(proof);
    superconnect::auth::PairSecret secret = {};
    ScopedZero secret_zero(secret);
    superconnect::auth::AuthNonce nonce = {};
    ScopedZero nonce_zero(nonce);
    std::string prover_id;
    std::string verifier_id;
    if (!ReadBytes(env, args[0], &proof) || !ReadBytes(env, args[1], &secret) ||
        !ReadPeerId(env, args[2], &prover_id) || !ReadPeerId(env, args[3], &verifier_id) ||
        !ReadBytes(env, args[4], &nonce)) {
        return ThrowAuth(env);
    }
    const ScStatus status = superconnect::auth::VerifyProof(
        proof, secret, prover_id, verifier_id, nonce);
    if (status == SC_OK) return Bool(env, true);
    if (status == SC_AUTHENTICATION_FAILED) return Bool(env, false);
    return ThrowAuth(env);
}

napi_value CoreAuthPublicKey(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 1) {
        return ThrowAuth(env);
    }
    superconnect::auth::PrivateScalar scalar = {};
    ScopedZero scalar_zero(scalar);
    superconnect::auth::PublicKey public_key = {};
    if (!ReadBytes(env, args[0], &scalar) ||
        superconnect::auth::DerivePublicKey(scalar, &public_key) != SC_OK) {
        return ThrowAuth(env);
    }
    return CreateBytes(env, public_key);
}

napi_value CoreAuthDerivePairKey(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3] = {nullptr, nullptr, nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 3) {
        return ThrowAuth(env);
    }
    superconnect::auth::PrivateScalar scalar = {};
    ScopedZero scalar_zero(scalar);
    superconnect::auth::PublicKey peer_public = {};
    superconnect::auth::PairingSalt salt = {};
    ScopedZero salt_zero(salt);
    superconnect::auth::PairKey key = {};
    ScopedZero key_zero(key);
    if (!ReadBytes(env, args[0], &scalar) || !ReadBytes(env, args[1], &peer_public) ||
        !ReadBytes(env, args[2], &salt) ||
        superconnect::auth::DerivePairKey(scalar, peer_public, salt, &key) != SC_OK) {
        return ThrowAuth(env);
    }
    return CreateBytes(env, key);
}

napi_value CoreAuthSealPairSecret(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3] = {nullptr, nullptr, nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 3) {
        return ThrowAuth(env);
    }
    superconnect::auth::PairSecret secret = {};
    ScopedZero secret_zero(secret);
    superconnect::auth::PairKey key = {};
    ScopedZero key_zero(key);
    superconnect::auth::AeadNonce nonce = {};
    ScopedZero nonce_zero(nonce);
    superconnect::auth::SealedPairSecret sealed = {};
    ScopedZero sealed_zero(sealed);
    if (!ReadBytes(env, args[0], &secret) || !ReadBytes(env, args[1], &key) ||
        !ReadBytes(env, args[2], &nonce) ||
        superconnect::auth::SealPairSecret(secret, key, nonce, &sealed) != SC_OK) {
        return ThrowAuth(env);
    }
    return CreateBytes(env, sealed);
}

napi_value CoreAuthOpenPairSecret(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3] = {nullptr, nullptr, nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 3) {
        return ThrowAuth(env);
    }
    superconnect::auth::SealedPairSecret sealed = {};
    ScopedZero sealed_zero(sealed);
    superconnect::auth::PairKey key = {};
    ScopedZero key_zero(key);
    superconnect::auth::AeadNonce nonce = {};
    ScopedZero nonce_zero(nonce);
    superconnect::auth::PairSecret secret = {};
    ScopedZero secret_zero(secret);
    if (!ReadBytes(env, args[0], &sealed) || !ReadBytes(env, args[1], &key) ||
        !ReadBytes(env, args[2], &nonce) ||
        superconnect::auth::OpenPairSecret(sealed, key, nonce, &secret) != SC_OK) {
        return ThrowAuth(env);
    }
    return CreateBytes(env, secret);
}

} // namespace

void RegisterCoreAuthNapi(napi_env env, napi_value exports) {
    napi_property_descriptor descriptors[] = {
        {"coreAuthAbiVersion", nullptr, CoreAuthAbiVersion, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreAuthWireEncode", nullptr, CoreAuthWireEncode, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreAuthWireDecode", nullptr, CoreAuthWireDecode, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreAuthValidatePeerId", nullptr, CoreAuthValidatePeerId, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreAuthCreateProof", nullptr, CoreAuthCreateProof, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreAuthVerifyProof", nullptr, CoreAuthVerifyProof, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreAuthPublicKey", nullptr, CoreAuthPublicKey, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreAuthDerivePairKey", nullptr, CoreAuthDerivePairKey, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreAuthSealPairSecret", nullptr, CoreAuthSealPairSecret, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreAuthOpenPairSecret", nullptr, CoreAuthOpenPairSecret, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    if (napi_define_properties(env, exports, sizeof(descriptors) / sizeof(descriptors[0]),
                               descriptors) != napi_ok) {
        napi_throw_error(env, nullptr, "failed to register Rust authentication NAPI");
    }
}
