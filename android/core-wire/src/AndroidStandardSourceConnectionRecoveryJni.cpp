#include "AndroidStandardSourceConnectionRecoveryBridge.h"

#include <jni.h>

#include <cstdint>
#include <vector>

namespace recovery = superconnect::android_standard_recovery;
namespace {
void Throw(JNIEnv* env, const char* message) {
    const auto klass = env->FindClass("java/lang/IllegalStateException");
    if (klass != nullptr) env->ThrowNew(klass, message);
}
recovery::Handle* Handle(jlong value) {
    return reinterpret_cast<recovery::Handle*>(static_cast<std::uintptr_t>(value));
}
jlong HandleValue(recovery::Handle* value) {
    return static_cast<jlong>(reinterpret_cast<std::uintptr_t>(value));
}
jlongArray LongArray(JNIEnv* env, const std::vector<jlong>& values) {
    const auto result = env->NewLongArray(static_cast<jsize>(values.size()));
    if (result != nullptr && !values.empty()) {
        env->SetLongArrayRegion(result, 0, static_cast<jsize>(values.size()), values.data());
    }
    return result;
}
}  // namespace

extern "C" JNIEXPORT jint JNICALL
Java_com_superconnect_receiver_StandardSourceConnectionRecoveryNative_nativeAbiVersion(JNIEnv*, jobject) {
    return static_cast<jint>(sc_android_standard_connection_recovery_active_marker_v1());
}

extern "C" JNIEXPORT jlong JNICALL
Java_com_superconnect_receiver_StandardSourceConnectionRecoveryNative_nativeNew(
    JNIEnv* env, jobject, jlong first_request_id) {
    recovery::Handle* output = nullptr;
    const auto status = recovery::New(static_cast<std::uint64_t>(first_request_id), &output);
    if (status != SC_OK || output == nullptr) { Throw(env, "Rust recovery creation failed"); return 0; }
    return HandleValue(output);
}

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_StandardSourceConnectionRecoveryNative_nativeApply(
    JNIEnv* env, jobject, jlong handle_value, jint type, jint value, jlong generation,
    jlong endpoint_id, jlong attempt_id, jlong timer_token, jlong session_generation) {
    recovery::Effects effects{};
    const recovery::Event event{
        static_cast<std::uint32_t>(type), static_cast<std::uint32_t>(value),
        static_cast<std::uint64_t>(generation), static_cast<std::uint64_t>(endpoint_id),
        static_cast<std::uint64_t>(attempt_id), static_cast<std::uint64_t>(timer_token),
        static_cast<std::uint64_t>(session_generation),
    };
    if (recovery::Apply(Handle(handle_value), event, &effects) != SC_OK) {
        Throw(env, "Rust recovery apply failed"); return nullptr;
    }
    std::vector<jlong> output;
    output.reserve(1 + effects.written * 8);
    output.push_back(static_cast<jlong>(effects.written));
    for (std::size_t index = 0; index < effects.written; ++index) {
        const auto& effect = effects.values[index];
        output.insert(output.end(), {
            effect.type, effect.value, static_cast<jlong>(effect.generation),
            static_cast<jlong>(effect.endpoint_id), static_cast<jlong>(effect.attempt_id),
            static_cast<jlong>(effect.timer_token), static_cast<jlong>(effect.session_generation),
            static_cast<jlong>(effect.delay_ms),
        });
    }
    return LongArray(env, output);
}

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_StandardSourceConnectionRecoveryNative_nativeSnapshot(
    JNIEnv* env, jobject, jlong handle_value) {
    ScConnectionRecoverySnapshotV1 snapshot{};
    if (recovery::Snapshot(Handle(handle_value), &snapshot) != SC_OK) {
        Throw(env, "Rust recovery snapshot failed"); return nullptr;
    }
    return LongArray(env, {
        snapshot.phase, static_cast<jlong>(snapshot.path_generation),
        static_cast<jlong>(snapshot.discovery_generation), static_cast<jlong>(snapshot.attempt_id),
        static_cast<jlong>(snapshot.retry_timer_token),
        static_cast<jlong>(snapshot.recovery_timer_token),
        static_cast<jlong>(snapshot.session_generation), snapshot.api_version,
    });
}

extern "C" JNIEXPORT void JNICALL
Java_com_superconnect_receiver_StandardSourceConnectionRecoveryNative_nativeFree(
    JNIEnv* env, jobject, jlong handle_value) {
    if (recovery::Free(Handle(handle_value)) != SC_OK) Throw(env, "Rust recovery free failed");
}
