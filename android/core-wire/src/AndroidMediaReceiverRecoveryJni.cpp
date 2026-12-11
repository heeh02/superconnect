#include "AndroidMediaReceiverRecoveryBridge.h"

#include <jni.h>

#include <cstdint>
#include <vector>

namespace recovery = superconnect::android_media_receiver_recovery;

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
          status == SC_INVALID_ARGUMENT ? operation : "Rust receiver recovery ABI operation failed");
}

}  // namespace

extern "C" JNIEXPORT jint JNICALL
Java_com_superconnect_receiver_MediaReceiverRecoveryNative_nativeAbiVersion(JNIEnv*, jobject) {
    return static_cast<jint>(recovery::Marker());
}

extern "C" JNIEXPORT jlong JNICALL
Java_com_superconnect_receiver_MediaReceiverRecoveryNative_nativeNew(
    JNIEnv* env, jobject, jlong decoder_generation) {
    recovery::Handle* output = nullptr;
    const auto status = recovery::New(static_cast<std::uint64_t>(decoder_generation), &output);
    if (status != SC_OK || output == nullptr) {
        ThrowStatus(env, status, "invalid receiver media recovery configuration");
        return 0;
    }
    return HandleValue(output);
}

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_MediaReceiverRecoveryNative_nativeApply(
    JNIEnv* env, jobject, jlong handle_value, jint type, jboolean keyframe,
    jlong decoder_generation, jlong stream_epoch, jlong recovery_id, jlong source_frame_id) {
    recovery::Result result{};
    const recovery::Event event{
        static_cast<std::uint32_t>(type), keyframe == JNI_TRUE ? 1U : 0U,
        static_cast<std::uint64_t>(decoder_generation), static_cast<std::uint64_t>(stream_epoch),
        static_cast<std::uint64_t>(recovery_id), static_cast<std::uint64_t>(source_frame_id),
    };
    const auto status = recovery::Apply(Handle(handle_value), event, &result);
    if (status != SC_OK) {
        ThrowStatus(env, status, "invalid receiver media recovery event");
        return nullptr;
    }
    return Longs(env, {
        static_cast<jlong>(result.kind), static_cast<jlong>(result.reason),
        static_cast<jlong>(result.decoder_generation), static_cast<jlong>(result.stream_epoch),
        static_cast<jlong>(result.recovery_id), static_cast<jlong>(result.source_frame_id),
        static_cast<jlong>(SC_API_VERSION_V1),
    });
}

extern "C" JNIEXPORT void JNICALL
Java_com_superconnect_receiver_MediaReceiverRecoveryNative_nativeFree(
    JNIEnv* env, jobject, jlong handle_value) {
    const auto status = recovery::Free(Handle(handle_value));
    if (status != SC_OK) ThrowStatus(env, status, "receiver media recovery free failed");
}
