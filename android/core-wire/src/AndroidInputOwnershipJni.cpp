#include "AndroidInputOwnershipBridge.h"

#include <jni.h>

#include <array>
#include <cstdint>
#include <cstring>
#include <vector>

namespace ownership = superconnect::android_input_ownership;

namespace {

void Throw(JNIEnv* env, const char* type, const char* message) {
    const auto klass = env->FindClass(type);
    if (klass != nullptr) env->ThrowNew(klass, message);
}

void ThrowStatus(JNIEnv* env, ScStatus status) {
    Throw(env, status == SC_INVALID_ARGUMENT ? "java/lang/IllegalArgumentException"
                                             : "java/lang/IllegalStateException",
          status == SC_INVALID_ARGUMENT ? "Rust input ownership ABI rejected input"
                                        : "Rust input ownership ABI operation failed");
}

ownership::Handle* Handle(jlong value) {
    return reinterpret_cast<ownership::Handle*>(static_cast<std::uintptr_t>(value));
}

jlong HandleValue(ownership::Handle* value) {
    return static_cast<jlong>(reinterpret_cast<std::uintptr_t>(value));
}

template <std::size_t Size>
jlongArray LongArray(JNIEnv* env, const std::array<jlong, Size>& values) {
    const auto output = env->NewLongArray(static_cast<jsize>(Size));
    if (output != nullptr) {
        env->SetLongArrayRegion(output, 0, static_cast<jsize>(Size), values.data());
    }
    return output;
}

}  // namespace

extern "C" JNIEXPORT jint JNICALL
Java_com_superconnect_receiver_InputOwnershipNative_nativeAbiVersion(JNIEnv*, jobject) {
    return static_cast<jint>(sc_android_input_ownership_active_marker_v1());
}

extern "C" JNIEXPORT jlong JNICALL
Java_com_superconnect_receiver_InputOwnershipNative_nativeNew(
    JNIEnv* env, jobject, jlong first_action_id) {
    if (first_action_id <= 0) {
        Throw(env, "java/lang/IllegalArgumentException", "invalid input ownership config");
        return 0;
    }
    ownership::Handle* output = nullptr;
    const auto status = ownership::New(static_cast<std::uint64_t>(first_action_id), &output);
    if (status != SC_OK || output == nullptr) {
        ThrowStatus(env, status);
        return 0;
    }
    return HandleValue(output);
}

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_InputOwnershipNative_nativeApply(
    JNIEnv* env, jobject, jlong handle_value, jint type, jint value, jlong generation,
    jlong sequence, jlong driver_operation_id, jlong remote_reset_id) {
    if (Handle(handle_value) == nullptr || type <= 0 || value < 0 || generation <= 0 ||
        sequence < 0 || driver_operation_id < 0 || remote_reset_id < 0) {
        Throw(env, "java/lang/IllegalArgumentException", "invalid input ownership event");
        return nullptr;
    }
    ownership::Event event{};
    event.type = static_cast<std::uint32_t>(type);
    event.value = static_cast<std::uint32_t>(value);
    event.generation = static_cast<std::uint64_t>(generation);
    event.sequence = static_cast<std::uint64_t>(sequence);
    event.driver_operation_id = static_cast<std::uint64_t>(driver_operation_id);
    event.remote_reset_id = static_cast<std::uint64_t>(remote_reset_id);
    ownership::Effects effects{};
    const auto status = ownership::Apply(Handle(handle_value), event, &effects);
    if (status != SC_OK) {
        ThrowStatus(env, status);
        return nullptr;
    }
    constexpr std::size_t kFields = 6;
    std::array<jlong, 1 + SC_INPUT_OWNERSHIP_MAX_EFFECTS * kFields> values{};
    values[0] = static_cast<jlong>(effects.written);
    for (std::size_t index = 0; index < effects.written; ++index) {
        const auto& effect = effects.values[index];
        const auto offset = 1 + index * kFields;
        values[offset] = effect.type;
        values[offset + 1] = effect.value;
        values[offset + 2] = static_cast<jlong>(effect.generation);
        values[offset + 3] = static_cast<jlong>(effect.sequence);
        values[offset + 4] = static_cast<jlong>(effect.driver_operation_id);
        values[offset + 5] = static_cast<jlong>(effect.remote_reset_id);
    }
    return LongArray(env, values);
}

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_InputOwnershipNative_nativeSnapshot(
    JNIEnv* env, jobject, jlong handle_value) {
    ScInputOwnershipSnapshotV1 snapshot{};
    const auto status = ownership::Snapshot(Handle(handle_value), &snapshot);
    if (status != SC_OK) {
        ThrowStatus(env, status);
        return nullptr;
    }
    return LongArray(env, std::array<jlong, 2>{
        static_cast<jlong>(snapshot.state),
        static_cast<jlong>(snapshot.active_generation),
    });
}

extern "C" JNIEXPORT jbyteArray JNICALL
Java_com_superconnect_receiver_InputOwnershipNative_nativeEncodeInputReset(
    JNIEnv* env, jobject, jstring reason) {
    if (reason == nullptr) return nullptr;
    const jsize chars = env->GetStringLength(reason);
    const jsize length = env->GetStringUTFLength(reason);
    if (chars <= 0 || chars != length || length > SC_INPUT_RESET_REASON_MAX_BYTES_V1) return nullptr;
    ScInputResetWireV1 wire{};
    wire.struct_size = sizeof(wire);
    wire.api_version = SC_API_VERSION_V1;
    wire.reason_size = static_cast<std::uint32_t>(length);
    env->GetStringUTFRegion(reason, 0, chars, reinterpret_cast<char*>(wire.reason));
    if (env->ExceptionCheck()) return nullptr;
    std::size_t needed = 0;
    if (sc_input_reset_wire_encode_v1(&wire, nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL ||
        needed == 0 || needed > 160) return nullptr;
    std::vector<std::uint8_t> bytes(needed);
    const std::size_t capacity = needed;
    if (sc_input_reset_wire_encode_v1(&wire, bytes.data(), bytes.size(), &needed) != SC_OK ||
        needed != capacity) return nullptr;
    const auto output = env->NewByteArray(static_cast<jsize>(bytes.size()));
    if (output != nullptr) env->SetByteArrayRegion(
        output, 0, static_cast<jsize>(bytes.size()), reinterpret_cast<const jbyte*>(bytes.data()));
    return env->ExceptionCheck() ? nullptr : output;
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_superconnect_receiver_InputOwnershipNative_nativeDecodeInputReset(
    JNIEnv* env, jobject, jbyteArray source) {
    if (source == nullptr) return nullptr;
    const jsize length = env->GetArrayLength(source);
    if (length < 0 || length > 160) return nullptr;
    std::vector<std::uint8_t> bytes(static_cast<std::size_t>(length));
    if (length != 0) env->GetByteArrayRegion(
        source, 0, length, reinterpret_cast<jbyte*>(bytes.data()));
    if (env->ExceptionCheck()) return nullptr;
    ScInputResetWireV1 wire{};
    wire.struct_size = sizeof(wire);
    wire.api_version = SC_API_VERSION_V1;
    if (sc_input_reset_wire_decode_v1(bytes.data(), bytes.size(), &wire) != SC_OK) return nullptr;
    std::array<char, SC_INPUT_RESET_REASON_MAX_BYTES_V1 + 1> reason{};
    std::memcpy(reason.data(), wire.reason, wire.reason_size);
    return env->NewStringUTF(reason.data());
}

extern "C" JNIEXPORT void JNICALL
Java_com_superconnect_receiver_InputOwnershipNative_nativeFree(
    JNIEnv* env, jobject, jlong handle_value) {
    const auto status = ownership::Free(Handle(handle_value));
    if (status != SC_OK) ThrowStatus(env, status);
}
