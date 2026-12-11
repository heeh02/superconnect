#include "AndroidStandardSourceMediaRecoveryBridge.h"

#include <jni.h>

#include <cstdint>
#include <vector>

namespace recovery = superconnect::android_standard_media_recovery;

namespace {

void Throw(JNIEnv* env, const char* type, const char* message) {
    const auto klass = env->FindClass(type);
    if (klass != nullptr) env->ThrowNew(klass, message);
}

recovery::Handle* Handle(jlong value) {
    return reinterpret_cast<recovery::Handle*>(static_cast<std::uintptr_t>(value));
}

jlong HandleValue(recovery::Handle* value) {
    return static_cast<jlong>(reinterpret_cast<std::uintptr_t>(value));
}

jbyteArray Bytes(JNIEnv* env, const std::vector<std::uint8_t>& value) {
    const auto result = env->NewByteArray(static_cast<jsize>(value.size()));
    if (result != nullptr && !value.empty()) {
        env->SetByteArrayRegion(result, 0, static_cast<jsize>(value.size()),
                                reinterpret_cast<const jbyte*>(value.data()));
    }
    return result;
}

jlongArray Longs(JNIEnv* env, const std::vector<jlong>& value) {
    const auto result = env->NewLongArray(static_cast<jsize>(value.size()));
    if (result != nullptr && !value.empty()) {
        env->SetLongArrayRegion(result, 0, static_cast<jsize>(value.size()), value.data());
    }
    return result;
}

void ThrowStatus(JNIEnv* env, ScStatus status, const char* operation) {
    Throw(env, status == SC_INVALID_ARGUMENT ? "java/lang/IllegalArgumentException"
                                             : "java/lang/IllegalStateException",
          status == SC_INVALID_ARGUMENT ? operation : "Rust media recovery ABI operation failed");
}

}  // namespace

extern "C" JNIEXPORT jint JNICALL
Java_com_superconnect_receiver_MediaRecoveryNative_nativeAbiVersion(JNIEnv*, jobject) {
    return static_cast<jint>(recovery::Marker());
}

extern "C" JNIEXPORT jlong JNICALL
Java_com_superconnect_receiver_MediaRecoveryNative_nativeNew(
    JNIEnv* env, jobject, jlong generation, jint max_attempts,
    jlong first_recovery_id, jlong first_timer_id) {
    recovery::Handle* output = nullptr;
    const auto status = recovery::New(
        static_cast<std::uint64_t>(generation), static_cast<std::uint32_t>(max_attempts),
        static_cast<std::uint64_t>(first_recovery_id), static_cast<std::uint64_t>(first_timer_id),
        &output);
    if (status != SC_OK || output == nullptr) {
        ThrowStatus(env, status, "invalid media recovery configuration");
        return 0;
    }
    return HandleValue(output);
}

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_MediaRecoveryNative_nativeApply(
    JNIEnv* env, jobject, jlong handle_value, jint type, jlong generation,
    jlong recovery_id, jlong timer_id, jlong source_frame_id) {
    recovery::Effects effects{};
    const recovery::Event event{
        static_cast<std::uint32_t>(type), static_cast<std::uint64_t>(generation),
        static_cast<std::uint64_t>(recovery_id), static_cast<std::uint64_t>(timer_id),
        static_cast<std::uint64_t>(source_frame_id),
    };
    const auto status = recovery::Apply(Handle(handle_value), event, &effects);
    if (status != SC_OK) {
        ThrowStatus(env, status, "invalid media recovery event");
        return nullptr;
    }
    std::vector<jlong> result;
    result.reserve(1 + effects.written * 8);
    result.push_back(static_cast<jlong>(effects.written));
    for (std::size_t index = 0; index < effects.written; ++index) {
        const auto& effect = effects.values[index];
        result.insert(result.end(), {
            static_cast<jlong>(effect.type), static_cast<jlong>(effect.value),
            static_cast<jlong>(effect.generation), static_cast<jlong>(effect.recovery_id),
            static_cast<jlong>(effect.timer_id), static_cast<jlong>(effect.source_frame_id),
            static_cast<jlong>(effect.reserved), static_cast<jlong>(effect.api_version),
        });
    }
    return Longs(env, result);
}

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_MediaRecoveryNative_nativeSnapshot(
    JNIEnv* env, jobject, jlong handle_value) {
    ScMediaRecoverySnapshotV1 snapshot{};
    const auto status = recovery::Snapshot(Handle(handle_value), &snapshot);
    if (status != SC_OK) {
        ThrowStatus(env, status, "invalid media recovery handle");
        return nullptr;
    }
    return Longs(env, {
        static_cast<jlong>(snapshot.state), static_cast<jlong>(snapshot.auxiliary_active),
        static_cast<jlong>(snapshot.generation), static_cast<jlong>(snapshot.recovery_id),
        static_cast<jlong>(snapshot.timer_id), static_cast<jlong>(snapshot.source_frame_id),
        static_cast<jlong>(snapshot.attempt), static_cast<jlong>(snapshot.api_version),
    });
}

extern "C" JNIEXPORT jbyteArray JNICALL
Java_com_superconnect_receiver_MediaRecoveryNative_nativeEncodeWire(
    JNIEnv* env, jobject, jint type, jlong generation, jlong recovery_id, jlong source_frame_id) {
    std::vector<std::uint8_t> output;
    const auto status = recovery::EncodeWire(
        static_cast<std::uint32_t>(type), static_cast<std::uint64_t>(generation),
        static_cast<std::uint64_t>(recovery_id), static_cast<std::uint64_t>(source_frame_id),
        &output);
    if (status != SC_OK) {
        if (status == SC_INVALID_ARGUMENT) return nullptr;
        ThrowStatus(env, status, "media recovery wire encode failed");
        return nullptr;
    }
    return Bytes(env, output);
}

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_MediaRecoveryNative_nativeDecodeWire(
    JNIEnv* env, jobject, jbyteArray source, jint expected_type) {
    if (source == nullptr || expected_type < SC_MEDIA_RECOVERY_WIRE_ANCHOR ||
        expected_type > SC_MEDIA_RECOVERY_WIRE_OUTPUT) return nullptr;
    const auto length = env->GetArrayLength(source);
    if (length < 0 || length > 512) return nullptr;
    std::vector<std::uint8_t> bytes(static_cast<std::size_t>(length));
    if (length != 0) {
        env->GetByteArrayRegion(source, 0, length, reinterpret_cast<jbyte*>(bytes.data()));
        if (env->ExceptionCheck()) return nullptr;
    }
    ScMediaRecoveryWireV1 output{};
    const auto status = recovery::DecodeWire(bytes.data(), bytes.size(), &output);
    if (status != SC_OK || output.message_type != static_cast<std::uint32_t>(expected_type)) {
        return nullptr;
    }
    return Longs(env, {
        static_cast<jlong>(output.message_type), static_cast<jlong>(output.generation),
        static_cast<jlong>(output.recovery_id), static_cast<jlong>(output.source_frame_id),
        static_cast<jlong>(output.api_version),
    });
}

extern "C" JNIEXPORT void JNICALL
Java_com_superconnect_receiver_MediaRecoveryNative_nativeFree(
    JNIEnv* env, jobject, jlong handle_value) {
    const auto status = recovery::Free(Handle(handle_value));
    if (status != SC_OK) ThrowStatus(env, status, "media recovery free failed");
}
