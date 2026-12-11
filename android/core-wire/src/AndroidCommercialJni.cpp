#include <jni.h>
#include <algorithm>
#include <cstdint>
#include <string>
#include <vector>

#include "superconnect_commercial.h"

namespace {

std::vector<uint8_t> bytes(JNIEnv* env, jbyteArray value, jsize maximum) {
    if (value == nullptr) return {};
    const jsize length = env->GetArrayLength(value);
    if (length <= 0 || length > maximum) return {};
    std::vector<uint8_t> output(static_cast<size_t>(length));
    env->GetByteArrayRegion(value, 0, length, reinterpret_cast<jbyte*>(output.data()));
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
        std::fill(output.begin(), output.end(), 0);
        return {};
    }
    return output;
}

std::string utf8(JNIEnv* env, jstring value, size_t maximum) {
    if (value == nullptr) return {};
    const char* raw = env->GetStringUTFChars(value, nullptr);
    if (raw == nullptr) return {};
    std::string output(raw);
    env->ReleaseStringUTFChars(value, raw);
    if (output.empty() || output.size() > maximum) return {};
    return output;
}

void clear(std::vector<uint8_t>& value) {
    std::fill(value.begin(), value.end(), 0);
}

}  // namespace

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_CommercialGrantNative_nativeVerify(
    JNIEnv* env,
    jobject,
    jbyteArray token_value,
    jbyteArray public_key_value,
    jstring issuer_value,
    jstring audience_value,
    jbyteArray device_thumbprint_value,
    jlong wall_clock,
    jlong trusted_server_time) {
    std::vector<uint8_t> token = bytes(env, token_value, 4096);
    std::vector<uint8_t> public_key = bytes(env, public_key_value, 65);
    std::vector<uint8_t> thumbprint = bytes(env, device_thumbprint_value, 32);
    const std::string issuer = utf8(env, issuer_value, 256);
    const std::string audience = utf8(env, audience_value, 128);
    ScCommercialVerifiedGrantV1 output{};
    uint32_t status = SC_COMMERCIAL_STATUS_INPUT_LENGTH;
    if (!token.empty() && public_key.size() == 65 && thumbprint.size() == 32 &&
        !issuer.empty() && !audience.empty() && wall_clock >= 0 && trusted_server_time >= 0) {
        status = sc_commercial_grant_verify_v1(
            token.data(), token.size(), public_key.data(), public_key.size(),
            reinterpret_cast<const uint8_t*>(issuer.data()), issuer.size(),
            reinterpret_cast<const uint8_t*>(audience.data()), audience.size(),
            thumbprint.data(), thumbprint.size(), static_cast<uint64_t>(wall_clock),
            static_cast<uint64_t>(trusted_server_time), &output);
    }
    clear(token);
    clear(public_key);
    clear(thumbprint);

    const jlong values[] = {
        static_cast<jlong>(status),
        static_cast<jlong>(output.grant),
        static_cast<jlong>(output.validity),
        static_cast<jlong>(output.issued_at_unix_seconds),
        static_cast<jlong>(output.expires_at_unix_seconds),
        static_cast<jlong>(output.offline_grace_until_unix_seconds),
        static_cast<jlong>(output.grant_version),
    };
    jlongArray result = env->NewLongArray(7);
    if (result != nullptr) env->SetLongArrayRegion(result, 0, 7, values);
    return result;
}
