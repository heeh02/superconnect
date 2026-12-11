#include "AndroidReceiverProgressBridge.h"
#include "superconnect_media_recovery.h"

#include <jni.h>

#include <array>
#include <cstdint>
#include <vector>

namespace progress = superconnect::android_receiver_progress;

namespace {

void Throw(JNIEnv* env, const char* type, const char* message) {
    const auto klass = env->FindClass(type);
    if (klass != nullptr) env->ThrowNew(klass, message);
}

void ThrowStatus(JNIEnv* env, ScStatus status) {
    Throw(env, status == SC_INVALID_ARGUMENT ? "java/lang/IllegalArgumentException"
                                             : "java/lang/IllegalStateException",
          status == SC_INVALID_ARGUMENT ? "Rust receiver progress ABI rejected input"
                                        : "Rust receiver progress ABI operation failed");
}

progress::Handle* Handle(jlong value) {
    return reinterpret_cast<progress::Handle*>(static_cast<std::uintptr_t>(value));
}

jlong HandleValue(progress::Handle* value) {
    return static_cast<jlong>(reinterpret_cast<std::uintptr_t>(value));
}

template <std::size_t Size>
jlongArray LongArray(JNIEnv* env, const std::array<jlong, Size>& values) {
    const auto result = env->NewLongArray(static_cast<jsize>(Size));
    if (result != nullptr) {
        env->SetLongArrayRegion(result, 0, static_cast<jsize>(Size), values.data());
    }
    return result;
}

jbyteArray ByteArray(JNIEnv* env, const std::vector<std::uint8_t>& values) {
    const auto result = env->NewByteArray(static_cast<jsize>(values.size()));
    if (result != nullptr && !values.empty()) {
        env->SetByteArrayRegion(result, 0, static_cast<jsize>(values.size()),
                                reinterpret_cast<const jbyte*>(values.data()));
    }
    return result;
}

}  // namespace

extern "C" JNIEXPORT jint JNICALL
Java_com_superconnect_receiver_ReceiverProgressNative_nativeAbiVersion(JNIEnv*, jobject) {
    return static_cast<jint>(sc_android_receiver_progress_active_marker_v1());
}

extern "C" JNIEXPORT jlong JNICALL
Java_com_superconnect_receiver_ReceiverProgressNative_nativeNew(
    JNIEnv* env, jobject, jint max_tracked_frames, jlong session_generation,
    jlong started_at_us) {
    if (max_tracked_frames <= 0 || session_generation <= 0 || started_at_us <= 0) {
        Throw(env, "java/lang/IllegalArgumentException", "invalid receiver progress config");
        return 0;
    }
    progress::Handle* output = nullptr;
    const auto status = progress::New(
        static_cast<std::uint32_t>(max_tracked_frames),
        static_cast<std::uint64_t>(session_generation),
        static_cast<std::uint64_t>(started_at_us), &output);
    if (status != SC_OK || output == nullptr) {
        ThrowStatus(env, status);
        return 0;
    }
    return HandleValue(output);
}

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_ReceiverProgressNative_nativeApply(
    JNIEnv* env, jobject, jlong handle_value, jint type, jboolean anchor,
    jint fatal_reason, jlong session_generation, jlong source_frame_id,
    jlong observed_at_us) {
    if (Handle(handle_value) == nullptr || type <= 0 || fatal_reason < 0 ||
        session_generation <= 0 || source_frame_id < 0 || observed_at_us <= 0) {
        Throw(env, "java/lang/IllegalArgumentException", "invalid receiver progress event");
        return nullptr;
    }
    progress::Event event{};
    event.type = static_cast<std::uint32_t>(type);
    event.anchor = anchor == JNI_TRUE;
    event.fatal_reason = static_cast<std::uint32_t>(fatal_reason);
    event.session_generation = static_cast<std::uint64_t>(session_generation);
    event.source_frame_id = static_cast<std::uint64_t>(source_frame_id);
    event.observed_at_us = static_cast<std::uint64_t>(observed_at_us);
    ScReceiverProgressEffectV1 effect{};
    const auto status = progress::Apply(Handle(handle_value), event, &effect);
    if (status != SC_OK) {
        ThrowStatus(env, status);
        return nullptr;
    }
    return LongArray(env, std::array<jlong, 11>{
        effect.type, effect.stage, effect.phase, effect.previous_phase,
        effect.ignore_reason, effect.fatal_reason, effect.flags,
        static_cast<jlong>(effect.session_generation),
        static_cast<jlong>(effect.source_frame_id),
        static_cast<jlong>(effect.flushed_frames), effect.api_version,
    });
}

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_ReceiverProgressNative_nativeSnapshot(
    JNIEnv* env, jobject, jlong handle_value, jlong observed_at_us) {
    if (Handle(handle_value) == nullptr || observed_at_us <= 0) {
        Throw(env, "java/lang/IllegalArgumentException", "invalid receiver progress snapshot input");
        return nullptr;
    }
    ScReceiverProgressSnapshotV1 snapshot{};
    const auto status = progress::Snapshot(
        Handle(handle_value), static_cast<std::uint64_t>(observed_at_us), &snapshot);
    if (status != SC_OK) {
        ThrowStatus(env, status);
        return nullptr;
    }
    std::array<jlong, 48> values{};
    values[0] = snapshot.phase;
    values[1] = snapshot.fatal_reason;
    values[2] = snapshot.bottleneck_stage;
    values[3] = snapshot.tracked_frames;
    values[4] = snapshot.in_flight_frames;
    values[5] = static_cast<jlong>(snapshot.session_generation);
    values[6] = static_cast<jlong>(snapshot.phase_since_us);
    values[7] = static_cast<jlong>(snapshot.phase_age_us);
    values[8] = static_cast<jlong>(snapshot.latest_event_at_us);
    std::size_t offset = 9;
    for (const auto value : snapshot.stage_counts) values[offset++] = static_cast<jlong>(value);
    for (const auto value : snapshot.latest_source_frame_ids) values[offset++] = static_cast<jlong>(value);
    for (const auto value : snapshot.latest_observed_at_us) values[offset++] = static_cast<jlong>(value);
    for (const auto value : snapshot.last_stage_latency_us) values[offset++] = static_cast<jlong>(value);
    for (const auto value : snapshot.max_stage_latency_us) values[offset++] = static_cast<jlong>(value);
    for (const auto value : snapshot.ignored_counts) values[offset++] = static_cast<jlong>(value);
    values[offset++] = static_cast<jlong>(snapshot.bottleneck_source_frame_id);
    values[offset++] = static_cast<jlong>(snapshot.bottleneck_since_us);
    values[offset++] = static_cast<jlong>(snapshot.bottleneck_age_us);
    values[offset++] = static_cast<jlong>(snapshot.reset_count);
    values[offset++] = static_cast<jlong>(snapshot.recovery_count);
    values[offset++] = static_cast<jlong>(snapshot.fatal_count);
    values[offset++] = snapshot.api_version;
    if (offset != values.size()) {
        Throw(env, "java/lang/IllegalStateException", "invalid receiver progress snapshot layout");
        return nullptr;
    }
    return LongArray(env, values);
}

extern "C" JNIEXPORT jbyteArray JNICALL
Java_com_superconnect_receiver_ReceiverProgressNative_nativeEncodeWire(
    JNIEnv* env, jobject, jlongArray record) {
    if (record == nullptr || env->GetArrayLength(record) != 11) return nullptr;
    std::array<jlong, 11> values{};
    env->GetLongArrayRegion(record, 0, static_cast<jsize>(values.size()), values.data());
    if (env->ExceptionCheck() || values[0] <= 0 || values[0] > UINT32_MAX ||
        values[1] <= 0 || values[10] < 0 || values[10] > 1) return nullptr;
    ScReceiverProgressWireV1 wire{};
    wire.struct_size = sizeof(wire);
    wire.api_version = SC_API_VERSION_V1;
    wire.session_generation = static_cast<std::uint32_t>(values[0]);
    wire.awaiting_keyframe = static_cast<std::uint32_t>(values[10]);
    wire.decoder_generation = static_cast<std::uint64_t>(values[1]);
    for (std::size_t index = 0; index < 4; ++index) {
        if (values[index + 2] < 0 || values[index + 6] < 0 ||
            values[index + 6] > UINT32_MAX) return nullptr;
        wire.stage_counts[index] = static_cast<std::uint64_t>(values[index + 2]);
        wire.latest_source_frame_ids[index] = static_cast<std::uint32_t>(values[index + 6]);
    }
    std::size_t needed = 0;
    if (sc_receiver_progress_wire_encode_v1(&wire, nullptr, 0, &needed) !=
            SC_BUFFER_TOO_SMALL || needed == 0 || needed > 1024) return nullptr;
    std::vector<std::uint8_t> output(needed);
    std::size_t written = 0;
    if (sc_receiver_progress_wire_encode_v1(
            &wire, output.data(), output.size(), &written) != SC_OK ||
        written != output.size()) return nullptr;
    return ByteArray(env, output);
}

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_ReceiverProgressNative_nativeDecodeWire(
    JNIEnv* env, jobject, jbyteArray source) {
    if (source == nullptr) return nullptr;
    const auto length = env->GetArrayLength(source);
    if (length < 0 || length > 1024) return nullptr;
    std::vector<std::uint8_t> bytes(static_cast<std::size_t>(length));
    if (length != 0) {
        env->GetByteArrayRegion(source, 0, length, reinterpret_cast<jbyte*>(bytes.data()));
        if (env->ExceptionCheck()) return nullptr;
    }
    ScReceiverProgressWireV1 wire{};
    wire.struct_size = sizeof(wire);
    wire.api_version = SC_API_VERSION_V1;
    if (sc_receiver_progress_wire_decode_v1(
            bytes.data(), bytes.size(), &wire) != SC_OK) return nullptr;
    std::array<jlong, 11> values{};
    values[0] = wire.session_generation;
    values[1] = static_cast<jlong>(wire.decoder_generation);
    for (std::size_t index = 0; index < 4; ++index) {
        values[index + 2] = static_cast<jlong>(wire.stage_counts[index]);
        values[index + 6] = wire.latest_source_frame_ids[index];
    }
    values[10] = wire.awaiting_keyframe;
    return LongArray(env, values);
}

extern "C" JNIEXPORT jbyteArray JNICALL
Java_com_superconnect_receiver_ReceiverProgressNative_nativeEncodeKeyframeRequest(
    JNIEnv* env, jobject, jint reason) {
    if (reason < SC_KEYFRAME_REQUEST_REASON_UNSPECIFIED ||
        reason > SC_KEYFRAME_REQUEST_REASON_CONFIG_REARM) return nullptr;
    ScKeyframeRequestWireV1 wire{};
    wire.struct_size = sizeof(wire);
    wire.api_version = SC_API_VERSION_V1;
    wire.reason = static_cast<std::uint32_t>(reason);
    std::size_t needed = 0;
    if (sc_keyframe_request_wire_encode_v1(&wire, nullptr, 0, &needed) !=
            SC_BUFFER_TOO_SMALL || needed == 0 || needed > 256) return nullptr;
    std::vector<std::uint8_t> output(needed);
    const std::size_t expected = needed;
    if (sc_keyframe_request_wire_encode_v1(
            &wire, output.data(), output.size(), &needed) != SC_OK ||
        needed != expected) return nullptr;
    return ByteArray(env, output);
}

extern "C" JNIEXPORT jint JNICALL
Java_com_superconnect_receiver_ReceiverProgressNative_nativeDecodeKeyframeRequest(
    JNIEnv* env, jobject, jbyteArray source) {
    if (source == nullptr) return -1;
    const auto length = env->GetArrayLength(source);
    if (length < 0 || length > 256) return -1;
    std::vector<std::uint8_t> bytes(static_cast<std::size_t>(length));
    if (length != 0) {
        env->GetByteArrayRegion(source, 0, length, reinterpret_cast<jbyte*>(bytes.data()));
        if (env->ExceptionCheck()) return -1;
    }
    ScKeyframeRequestWireV1 wire{};
    wire.struct_size = sizeof(wire);
    wire.api_version = SC_API_VERSION_V1;
    return sc_keyframe_request_wire_decode_v1(bytes.data(), bytes.size(), &wire) == SC_OK
        ? static_cast<jint>(wire.reason) : -1;
}

extern "C" JNIEXPORT jbyteArray JNICALL
Java_com_superconnect_receiver_ReceiverProgressNative_nativeEncodeVideoConfig(
    JNIEnv* env, jobject, jintArray record) {
    if (record == nullptr || env->GetArrayLength(record) != 6) return nullptr;
    std::array<jint, 6> values{};
    env->GetIntArrayRegion(record, 0, static_cast<jsize>(values.size()), values.data());
    if (env->ExceptionCheck()) return nullptr;
    ScVideoConfigWireV1 wire{};
    wire.struct_size = sizeof(wire);
    wire.api_version = SC_API_VERSION_V1;
    wire.codec = static_cast<std::uint32_t>(values[0]);
    wire.hdr = static_cast<std::uint32_t>(values[1]);
    wire.width = static_cast<std::uint32_t>(values[2]);
    wire.height = static_cast<std::uint32_t>(values[3]);
    wire.refresh_rate = static_cast<std::uint32_t>(values[4]);
    wire.low_latency = static_cast<std::uint8_t>(values[5]);
    std::size_t needed = 0;
    if (sc_video_config_wire_encode_v1(&wire, nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL ||
        needed == 0 || needed > 256) return nullptr;
    std::vector<std::uint8_t> output(needed);
    const auto capacity = needed;
    if (sc_video_config_wire_encode_v1(&wire, output.data(), output.size(), &needed) != SC_OK ||
        needed != capacity) return nullptr;
    return ByteArray(env, output);
}

extern "C" JNIEXPORT jintArray JNICALL
Java_com_superconnect_receiver_ReceiverProgressNative_nativeDecodeVideoConfig(
    JNIEnv* env, jobject, jbyteArray source) {
    if (source == nullptr) return nullptr;
    const auto length = env->GetArrayLength(source);
    if (length < 0 || length > 256) return nullptr;
    std::vector<std::uint8_t> bytes(static_cast<std::size_t>(length));
    if (length != 0) {
        env->GetByteArrayRegion(source, 0, length, reinterpret_cast<jbyte*>(bytes.data()));
        if (env->ExceptionCheck()) return nullptr;
    }
    ScVideoConfigWireV1 wire{};
    wire.struct_size = sizeof(wire);
    wire.api_version = SC_API_VERSION_V1;
    if (sc_video_config_wire_decode_v1(bytes.data(), bytes.size(), &wire) != SC_OK) return nullptr;
    const std::array<jint, 6> values{static_cast<jint>(wire.codec), static_cast<jint>(wire.hdr),
        static_cast<jint>(wire.width), static_cast<jint>(wire.height),
        static_cast<jint>(wire.refresh_rate), static_cast<jint>(wire.low_latency)};
    const auto result = env->NewIntArray(static_cast<jsize>(values.size()));
    if (result != nullptr) {
        env->SetIntArrayRegion(result, 0, static_cast<jsize>(values.size()), values.data());
    }
    return result;
}

extern "C" JNIEXPORT void JNICALL
Java_com_superconnect_receiver_ReceiverProgressNative_nativeFree(
    JNIEnv* env, jobject, jlong handle_value) {
    const auto status = progress::Free(Handle(handle_value));
    if (status != SC_OK) ThrowStatus(env, status);
}
