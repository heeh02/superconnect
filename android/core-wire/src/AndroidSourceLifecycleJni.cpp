#include "AndroidSourceLifecycleBridge.h"

#include <jni.h>

#include <array>
#include <cstdint>

namespace lifecycle = superconnect::android_source_lifecycle;

namespace {

void Throw(JNIEnv* env, const char* type, const char* message) {
    const auto klass = env->FindClass(type);
    if (klass != nullptr) env->ThrowNew(klass, message);
}

void ThrowStatus(JNIEnv* env, ScStatus status) {
    Throw(env, status == SC_INVALID_ARGUMENT ? "java/lang/IllegalArgumentException"
                                             : "java/lang/IllegalStateException",
          status == SC_INVALID_ARGUMENT ? "Rust source lifecycle ABI rejected input"
                                        : "Rust source lifecycle ABI operation failed");
}

lifecycle::Handle* Handle(jlong value) {
    return reinterpret_cast<lifecycle::Handle*>(static_cast<std::uintptr_t>(value));
}

jlong HandleValue(lifecycle::Handle* value) {
    return static_cast<jlong>(reinterpret_cast<std::uintptr_t>(value));
}

template <std::size_t Size>
jlongArray LongArray(JNIEnv* env, const std::array<jlong, Size>& values) {
    const auto output = env->NewLongArray(static_cast<jsize>(Size));
    if constexpr (Size > 0) {
        if (output == nullptr) return nullptr;
        env->SetLongArrayRegion(output, 0, static_cast<jsize>(Size), values.data());
    }
    return output;
}

}  // namespace

extern "C" JNIEXPORT jint JNICALL
Java_com_superconnect_receiver_StandardSourceLifecycleNative_nativeAbiVersion(JNIEnv*, jobject) {
    return static_cast<jint>(sc_android_standard_source_lifecycle_active_marker_v1());
}

extern "C" JNIEXPORT jlong JNICALL
Java_com_superconnect_receiver_StandardSourceLifecycleNative_nativeNew(
    JNIEnv* env, jobject, jlong first_generation) {
    lifecycle::Handle* output = nullptr;
    const auto status = lifecycle::New(static_cast<std::uint64_t>(first_generation), &output);
    if (status != SC_OK || output == nullptr) {
        ThrowStatus(env, status);
        return 0;
    }
    return HandleValue(output);
}

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_StandardSourceLifecycleNative_nativeApply(
    JNIEnv* env, jobject, jlong handle_value, jint type, jlong generation) {
    lifecycle::Effects effects{};
    const lifecycle::Event event{static_cast<std::uint32_t>(type),
                                 static_cast<std::uint64_t>(generation)};
    const auto status = lifecycle::Apply(Handle(handle_value), event, &effects);
    if (status != SC_OK) {
        ThrowStatus(env, status);
        return nullptr;
    }
    if (effects.written == 0) return LongArray(env, std::array<jlong, 0>{});
    if (effects.written != 1) {
        Throw(env, "java/lang/IllegalStateException", "invalid Rust source lifecycle effect count");
        return nullptr;
    }
    const auto& effect = effects.values[0];
    return LongArray(env, std::array<jlong, 3>{
        static_cast<jlong>(effect.type), static_cast<jlong>(effect.rejection),
        static_cast<jlong>(effect.generation)});
}

extern "C" JNIEXPORT jboolean JNICALL
Java_com_superconnect_receiver_StandardSourceLifecycleNative_nativeAcceptsCallback(
    JNIEnv* env, jobject, jlong handle_value, jlong generation) {
    bool accepted = false;
    const auto status = lifecycle::AcceptsCallback(
        Handle(handle_value), static_cast<std::uint64_t>(generation), &accepted);
    if (status != SC_OK) {
        ThrowStatus(env, status);
        return JNI_FALSE;
    }
    return accepted ? JNI_TRUE : JNI_FALSE;
}

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_StandardSourceLifecycleNative_nativeSnapshot(
    JNIEnv* env, jobject, jlong handle_value) {
    ScSourceLifecycleSnapshotV1 snapshot{};
    const auto status = lifecycle::Snapshot(Handle(handle_value), &snapshot);
    if (status != SC_OK) {
        ThrowStatus(env, status);
        return nullptr;
    }
    return LongArray(env, std::array<jlong, 4>{
        static_cast<jlong>(snapshot.phase), static_cast<jlong>(snapshot.active_generation),
        static_cast<jlong>(snapshot.last_generation), static_cast<jlong>(snapshot.api_version)});
}

extern "C" JNIEXPORT void JNICALL
Java_com_superconnect_receiver_StandardSourceLifecycleNative_nativeFree(
    JNIEnv* env, jobject, jlong handle_value) {
    const auto status = lifecycle::Free(Handle(handle_value));
    if (status != SC_OK) ThrowStatus(env, status);
}
