#include "AndroidListenerLifecycleBridge.h"
#include "AndroidWireBridge.h"

#include <jni.h>

#include <array>
#include <cstdint>

namespace listener = superconnect::android_listener;

namespace {

void Throw(JNIEnv* env, const char* type, const char* message) {
    const auto klass = env->FindClass(type);
    if (klass != nullptr) env->ThrowNew(klass, message);
}

void ThrowStatus(JNIEnv* env, ScStatus status) {
    Throw(env, status == SC_INVALID_ARGUMENT ? "java/lang/IllegalArgumentException"
                                             : "java/lang/IllegalStateException",
          status == SC_INVALID_ARGUMENT ? "Rust listener lifecycle ABI rejected input"
                                        : "Rust listener lifecycle ABI operation failed");
}

listener::Handle* Handle(jlong value) {
    return reinterpret_cast<listener::Handle*>(static_cast<std::uintptr_t>(value));
}

jlong HandleValue(listener::Handle* value) {
    return static_cast<jlong>(reinterpret_cast<std::uintptr_t>(value));
}

}  // namespace

extern "C" JNIEXPORT jint JNICALL
Java_com_superconnect_receiver_ListenerNative_nativeAbiVersion(JNIEnv*, jobject) {
    return static_cast<jint>(sc_android_wire_active_marker_v1());
}

extern "C" JNIEXPORT jlong JNICALL
Java_com_superconnect_receiver_ListenerNative_nativeNew(
    JNIEnv* env, jobject, jlongArray retry_delays) {
    if (retry_delays == nullptr) {
        Throw(env, "java/lang/IllegalArgumentException", "listener retry delays are required");
        return 0;
    }
    const auto count = env->GetArrayLength(retry_delays);
    if (count <= 0 || count > SC_LISTENER_MAX_BACKOFF_STEPS) {
        Throw(env, "java/lang/IllegalArgumentException", "invalid listener retry delay count");
        return 0;
    }
    std::array<jlong, SC_LISTENER_MAX_BACKOFF_STEPS> raw{};
    env->GetLongArrayRegion(retry_delays, 0, count, raw.data());
    if (env->ExceptionCheck()) return 0;
    std::array<std::uint64_t, SC_LISTENER_MAX_BACKOFF_STEPS> delays{};
    for (jsize index = 0; index < count; ++index) {
        if (raw[index] <= 0) {
            Throw(env, "java/lang/IllegalArgumentException", "listener retry delay must be positive");
            return 0;
        }
        delays[index] = static_cast<std::uint64_t>(raw[index]);
    }
    listener::Handle* output = nullptr;
    const auto status = listener::New(delays.data(), static_cast<std::size_t>(count), &output);
    if (status != SC_OK || output == nullptr) {
        ThrowStatus(env, status);
        return 0;
    }
    return HandleValue(output);
}

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_ListenerNative_nativeApply(
    JNIEnv* env, jobject, jlong handle_value, jint type, jint route,
    jlong endpoint_generation, jlong attempt_id, jlong timer_token) {
    if (Handle(handle_value) == nullptr || type <= 0 || route < 0 ||
        endpoint_generation < 0 || attempt_id < 0 || timer_token < 0) {
        Throw(env, "java/lang/IllegalArgumentException", "invalid listener lifecycle event");
        return nullptr;
    }
    listener::Event event{};
    event.type = static_cast<std::uint32_t>(type);
    event.route = static_cast<std::uint32_t>(route);
    event.endpoint_generation = static_cast<std::uint64_t>(endpoint_generation);
    event.attempt_id = static_cast<std::uint64_t>(attempt_id);
    event.timer_token = static_cast<std::uint64_t>(timer_token);
    constexpr std::size_t kFields = 8;
    std::array<jlong, 1 + SC_LISTENER_MAX_EFFECTS * kFields> values{};
    const auto result = env->NewLongArray(static_cast<jsize>(values.size()));
    if (result == nullptr) return nullptr;
    listener::Effects effects{};
    const auto status = listener::Apply(Handle(handle_value), event, &effects);
    if (status != SC_OK) {
        ThrowStatus(env, status);
        return nullptr;
    }
    values[0] = static_cast<jlong>(effects.written);
    for (std::size_t index = 0; index < effects.written; ++index) {
        const auto& effect = effects.values[index];
        const auto offset = 1 + index * kFields;
        values[offset] = effect.type;
        values[offset + 1] = effect.route;
        values[offset + 2] = effect.status;
        values[offset + 3] = effect.backoff_step;
        values[offset + 4] = static_cast<jlong>(effect.endpoint_generation);
        values[offset + 5] = static_cast<jlong>(effect.attempt_id);
        values[offset + 6] = static_cast<jlong>(effect.timer_token);
        values[offset + 7] = static_cast<jlong>(effect.delay_ms);
    }
    env->SetLongArrayRegion(result, 0, static_cast<jsize>(values.size()), values.data());
    return result;
}

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_ListenerNative_nativeSnapshot(
    JNIEnv* env, jobject, jlong handle_value) {
    if (Handle(handle_value) == nullptr) {
        Throw(env, "java/lang/IllegalArgumentException", "invalid listener lifecycle handle");
        return nullptr;
    }
    ScListenerLifecycleSnapshotV1 snapshot{};
    const auto status = listener::Snapshot(Handle(handle_value), &snapshot);
    if (status != SC_OK) {
        ThrowStatus(env, status);
        return nullptr;
    }
    constexpr std::size_t kFields = 14;
    const std::array<jlong, kFields> values{
        snapshot.running, snapshot.wired_enabled,
        static_cast<jlong>(snapshot.wireless_observation_generation),
        static_cast<jlong>(snapshot.wireless_endpoint_generation),
        snapshot.wired_phase, snapshot.wireless_phase,
        static_cast<jlong>(snapshot.wired_attempt_id),
        static_cast<jlong>(snapshot.wireless_attempt_id),
        static_cast<jlong>(snapshot.wired_retry_token),
        static_cast<jlong>(snapshot.wireless_retry_token),
        snapshot.wired_backoff_step, snapshot.wireless_backoff_step,
        static_cast<jlong>(snapshot.next_operation_id), snapshot.api_version,
    };
    const auto result = env->NewLongArray(static_cast<jsize>(values.size()));
    if (result != nullptr) {
        env->SetLongArrayRegion(result, 0, static_cast<jsize>(values.size()), values.data());
    }
    return result;
}

extern "C" JNIEXPORT void JNICALL
Java_com_superconnect_receiver_ListenerNative_nativeFree(
    JNIEnv* env, jobject, jlong handle_value) {
    const auto status = listener::Free(Handle(handle_value));
    if (status != SC_OK) ThrowStatus(env, status);
}
