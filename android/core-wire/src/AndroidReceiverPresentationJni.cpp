#include "AndroidReceiverPresentationBridge.h"

#include <jni.h>

#include <array>
#include <cstdint>

namespace presentation = superconnect::android_receiver_presentation;

namespace {

void Throw(JNIEnv* env, const char* type, const char* message) {
    const auto klass = env->FindClass(type);
    if (klass != nullptr) env->ThrowNew(klass, message);
}

void ThrowStatus(JNIEnv* env, ScStatus status) {
    Throw(env, status == SC_INVALID_ARGUMENT ? "java/lang/IllegalArgumentException"
                                             : "java/lang/IllegalStateException",
          status == SC_INVALID_ARGUMENT ? "Rust receiver presentation ABI rejected input"
                                        : "Rust receiver presentation ABI operation failed");
}

presentation::Handle* Handle(jlong value) {
    return reinterpret_cast<presentation::Handle*>(static_cast<std::uintptr_t>(value));
}

jlong HandleValue(presentation::Handle* value) {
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

std::array<jlong, 18> SnapshotRecord(const ScReceiverPresentationSnapshotV1& value) {
    return {
        value.phase, value.control, value.tone, value.reason, value.action,
        value.notice_reason, value.notice_action, value.projection,
        value.media_progress_phase, value.media_bottleneck, value.media_fatal_reason,
        value.flags, static_cast<jlong>(value.generation),
        static_cast<jlong>(value.progress_revision), value.video_width, value.video_height,
        value.retry_delay_ms, value.api_version,
    };
}

}  // namespace

extern "C" JNIEXPORT jint JNICALL
Java_com_superconnect_receiver_ReceiverPresentationNative_nativeAbiVersion(JNIEnv*, jobject) {
    return static_cast<jint>(sc_android_receiver_presentation_active_marker_v1());
}

extern "C" JNIEXPORT jlong JNICALL
Java_com_superconnect_receiver_ReceiverPresentationNative_nativeNew(
    JNIEnv* env, jobject, jboolean input_return_supported) {
    presentation::Handle* output = nullptr;
    const auto status = presentation::New(input_return_supported == JNI_TRUE, &output);
    if (status != SC_OK || output == nullptr) {
        ThrowStatus(env, status);
        return 0;
    }
    return HandleValue(output);
}

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_ReceiverPresentationNative_nativeApply(
    JNIEnv* env, jobject, jlong handle_value, jint type, jint reason, jint first,
    jint second, jint third, jint flags, jlong generation, jlong revision) {
    if (Handle(handle_value) == nullptr || type <= 0 || reason < 0 || first < 0 ||
        second < 0 || third < 0 || flags < 0 || generation < 0 || revision < 0) {
        Throw(env, "java/lang/IllegalArgumentException", "invalid receiver presentation event");
        return nullptr;
    }
    presentation::Event event{};
    event.type = static_cast<std::uint32_t>(type);
    event.reason = static_cast<std::uint32_t>(reason);
    event.first = static_cast<std::uint32_t>(first);
    event.second = static_cast<std::uint32_t>(second);
    event.third = static_cast<std::uint32_t>(third);
    event.flags = static_cast<std::uint32_t>(flags);
    event.generation = static_cast<std::uint64_t>(generation);
    event.revision = static_cast<std::uint64_t>(revision);
    ScReceiverPresentationUpdateV1 update{};
    const auto status = presentation::Apply(Handle(handle_value), event, &update);
    if (status != SC_OK) {
        ThrowStatus(env, status);
        return nullptr;
    }
    const auto snapshot = SnapshotRecord(update.snapshot);
    std::array<jlong, 21> values{};
    values[0] = update.accepted;
    values[1] = update.changed;
    values[2] = update.rejection;
    for (std::size_t index = 0; index < snapshot.size(); ++index) {
        values[index + 3] = snapshot[index];
    }
    return LongArray(env, values);
}

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_ReceiverPresentationNative_nativeSnapshot(
    JNIEnv* env, jobject, jlong handle_value) {
    ScReceiverPresentationSnapshotV1 snapshot{};
    const auto status = presentation::Snapshot(Handle(handle_value), &snapshot);
    if (status != SC_OK) {
        ThrowStatus(env, status);
        return nullptr;
    }
    return LongArray(env, SnapshotRecord(snapshot));
}

extern "C" JNIEXPORT void JNICALL
Java_com_superconnect_receiver_ReceiverPresentationNative_nativeFree(
    JNIEnv* env, jobject, jlong handle_value) {
    const auto status = presentation::Free(Handle(handle_value));
    if (status != SC_OK) ThrowStatus(env, status);
}
