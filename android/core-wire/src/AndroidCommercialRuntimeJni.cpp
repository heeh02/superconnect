#include <jni.h>

#include <algorithm>
#include <cstdint>
#include <string>
#include <vector>

#include "commercial_sdk.h"

namespace {

constexpr jsize kMaxConfigBytes = 16 * 1024;
constexpr jsize kMaxFieldBytes = 32 * 1024;
constexpr std::size_t kMaxOutcomeBytes = 64 * 1024;

std::vector<std::uint8_t> readBytes(JNIEnv* env, jbyteArray value, jsize maximum) {
    if (value == nullptr) return {};
    const auto length = env->GetArrayLength(value);
    if (length <= 0 || length > maximum) return {};
    std::vector<std::uint8_t> output(static_cast<std::size_t>(length));
    env->GetByteArrayRegion(value, 0, length, reinterpret_cast<jbyte*>(output.data()));
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
        std::fill(output.begin(), output.end(), 0);
        return {};
    }
    return output;
}

std::string readUtf8(JNIEnv* env, jstring value, jsize maximum) {
    if (value == nullptr) return {};
    const auto length = env->GetStringUTFLength(value);
    if (length <= 0 || length > maximum) return {};
    const auto* raw = env->GetStringUTFChars(value, nullptr);
    if (raw == nullptr) return {};
    std::string output(raw, static_cast<std::size_t>(length));
    env->ReleaseStringUTFChars(value, raw);
    return output;
}

void wipe(std::vector<std::uint8_t>& value) {
    std::fill(value.begin(), value.end(), 0);
}

void wipe(std::string& value) {
    std::fill(value.begin(), value.end(), '\0');
}

jbyteArray statusBytes(JNIEnv* env, std::int32_t status, const std::uint8_t* payload,
                        std::size_t payloadLength) {
    if (payloadLength > kMaxOutcomeBytes) payloadLength = 0;
    std::vector<std::uint8_t> output(4 + payloadLength);
    const auto encoded = static_cast<std::uint32_t>(status);
    output[0] = static_cast<std::uint8_t>(encoded >> 24);
    output[1] = static_cast<std::uint8_t>(encoded >> 16);
    output[2] = static_cast<std::uint8_t>(encoded >> 8);
    output[3] = static_cast<std::uint8_t>(encoded);
    if (payloadLength != 0) {
        std::copy(payload, payload + payloadLength, output.begin() + 4);
    }
    const auto result = env->NewByteArray(static_cast<jsize>(output.size()));
    if (result != nullptr) {
        env->SetByteArrayRegion(result, 0, static_cast<jsize>(output.size()),
                                reinterpret_cast<const jbyte*>(output.data()));
    }
    wipe(output);
    return result;
}

}  // namespace

extern "C" JNIEXPORT jint JNICALL
Java_com_superconnect_receiver_CommercialRuntimeNative_nativeAbiVersion(JNIEnv*, jobject) {
    return static_cast<jint>(sc_commercial_sdk_abi_version_v1());
}

extern "C" JNIEXPORT jlong JNICALL
Java_com_superconnect_receiver_CommercialRuntimeNative_nativeCreate(JNIEnv* env, jobject,
                                                                    jbyteArray config) {
    auto configBytes = readBytes(env, config, kMaxConfigBytes);
    if (configBytes.empty()) return 0;
    ScCommercialClientV1* client = nullptr;
    const auto status = sc_commercial_client_create_v1(
        configBytes.data(), configBytes.size(), &client);
    wipe(configBytes);
    if (status != SC_COMMERCIAL_OK || client == nullptr) {
        if (client != nullptr) sc_commercial_client_destroy_v1(client);
        return 0;
    }
    return reinterpret_cast<jlong>(client);
}

extern "C" JNIEXPORT jbyteArray JNICALL
Java_com_superconnect_receiver_CommercialRuntimeNative_nativePerform(JNIEnv* env, jobject,
                                                                     jlong handle, jint command) {
    if (handle == 0) return statusBytes(env, SC_COMMERCIAL_INVALID_ARGUMENT, nullptr, 0);
    auto* client = reinterpret_cast<ScCommercialClientV1*>(handle);
    ScCommercialBytesV1 outcome{};
    const auto status = sc_commercial_client_perform_v1(
        client, static_cast<std::uint32_t>(command), &outcome);
    const auto length = status == SC_COMMERCIAL_OK && outcome.data != nullptr &&
            outcome.len <= kMaxOutcomeBytes ? outcome.len : 0;
    const auto result = statusBytes(env, status, outcome.data, length);
    sc_commercial_bytes_free_v1(&outcome);
    return result;
}

extern "C" JNIEXPORT jint JNICALL
Java_com_superconnect_receiver_CommercialRuntimeNative_nativeAcceptRuntimeResume(
    JNIEnv* env, jobject, jlong handle, jstring sessionId, jlong sessionVersion) {
    if (handle == 0 || sessionVersion <= 0) return SC_COMMERCIAL_INVALID_ARGUMENT;
    const auto session = readUtf8(env, sessionId, kMaxFieldBytes);
    if (session.empty()) return SC_COMMERCIAL_INVALID_ARGUMENT;
    return static_cast<jint>(sc_commercial_client_accept_runtime_resume_v1(
        reinterpret_cast<ScCommercialClientV1*>(handle), session.data(), session.size(),
        static_cast<std::uint64_t>(sessionVersion)));
}

extern "C" JNIEXPORT jint JNICALL
Java_com_superconnect_receiver_CommercialRuntimeNative_nativeAcceptDeviceProof(
    JNIEnv* env, jobject, jlong handle, jstring challengeId, jstring publicKey,
    jstring signature) {
    if (handle == 0) return SC_COMMERCIAL_INVALID_ARGUMENT;
    auto challenge = readUtf8(env, challengeId, kMaxFieldBytes);
    auto publicKeyValue = readUtf8(env, publicKey, kMaxFieldBytes);
    auto signatureValue = readUtf8(env, signature, kMaxFieldBytes);
    if (challenge.empty() || publicKeyValue.empty() || signatureValue.empty()) {
        wipe(challenge);
        wipe(publicKeyValue);
        wipe(signatureValue);
        return SC_COMMERCIAL_INVALID_ARGUMENT;
    }
    const auto status = static_cast<jint>(sc_commercial_client_accept_device_proof_v1(
        reinterpret_cast<ScCommercialClientV1*>(handle), challenge.data(), challenge.size(),
        publicKeyValue.data(), publicKeyValue.size(), signatureValue.data(), signatureValue.size()));
    wipe(challenge);
    wipe(publicKeyValue);
    wipe(signatureValue);
    return status;
}

extern "C" JNIEXPORT jbyteArray JNICALL
Java_com_superconnect_receiver_CommercialRuntimeNative_nativeBuildDeviceProofMessage(
    JNIEnv* env, jobject, jstring payloadBase64Url, jstring audience, jbyteArray publicKeyValue) {
    auto payload = readUtf8(env, payloadBase64Url, kMaxFieldBytes);
    auto expectedAudience = readUtf8(env, audience, kMaxFieldBytes);
    auto publicKey = readBytes(env, publicKeyValue, 65);
    if (payload.empty() || expectedAudience.empty() || publicKey.size() != 65 ||
        publicKey[0] != 0x04) {
        wipe(payload);
        wipe(expectedAudience);
        wipe(publicKey);
        return nullptr;
    }
    ScCommercialBytesV1 signingMessage{};
    const auto status = sc_commercial_device_proof_signing_message_v1(
        payload.data(), payload.size(), expectedAudience.data(), expectedAudience.size(),
        publicKey.data(), publicKey.size(), &signingMessage);
    wipe(payload);
    wipe(expectedAudience);
    wipe(publicKey);
    if (status != SC_COMMERCIAL_OK || signingMessage.data == nullptr ||
        signingMessage.len == 0 || signingMessage.len > kMaxOutcomeBytes) {
        sc_commercial_bytes_free_v1(&signingMessage);
        return nullptr;
    }
    const auto result = env->NewByteArray(static_cast<jsize>(signingMessage.len));
    if (result != nullptr) {
        env->SetByteArrayRegion(result, 0, static_cast<jsize>(signingMessage.len),
                                reinterpret_cast<const jbyte*>(signingMessage.data));
    }
    sc_commercial_bytes_free_v1(&signingMessage);
    return result;
}

extern "C" JNIEXPORT jbyteArray JNICALL
Java_com_superconnect_receiver_CommercialRuntimeNative_nativeVerifyCachedLicenseV2(
    JNIEnv* env, jobject, jlong handle, jbyteArray tokenValue, jlong wallClock,
    jlong lastTrustedServerTime) {
    if (handle == 0 || wallClock <= 0 || lastTrustedServerTime <= 0) {
        return statusBytes(env, SC_COMMERCIAL_INVALID_ARGUMENT, nullptr, 0);
    }
    auto token = readBytes(env, tokenValue, 4 * 1024);
    if (token.empty()) {
        return statusBytes(env, SC_COMMERCIAL_INVALID_ARGUMENT, nullptr, 0);
    }
    ScCommercialBytesV1 verified{};
    const auto status = sc_commercial_client_verify_cached_license_v2(
        reinterpret_cast<ScCommercialClientV1*>(handle), token.data(), token.size(),
        static_cast<std::uint64_t>(wallClock),
        static_cast<std::uint64_t>(lastTrustedServerTime), &verified);
    const auto length = status == SC_COMMERCIAL_OK && verified.data != nullptr &&
            verified.len <= kMaxOutcomeBytes ? verified.len : 0;
    const auto result = statusBytes(env, status, verified.data, length);
    sc_commercial_bytes_free_v1(&verified);
    wipe(token);
    return result;
}

extern "C" JNIEXPORT void JNICALL
Java_com_superconnect_receiver_CommercialRuntimeNative_nativeDestroy(JNIEnv*, jobject, jlong handle) {
    if (handle != 0) {
        sc_commercial_client_destroy_v1(reinterpret_cast<ScCommercialClientV1*>(handle));
    }
}
