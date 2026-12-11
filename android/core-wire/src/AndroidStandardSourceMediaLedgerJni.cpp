#include "AndroidStandardSourceMediaLedgerBridge.h"

#include <jni.h>

#include <array>
#include <cstdint>

namespace media = superconnect::android_standard_media;

namespace {
void Throw(JNIEnv* env, const char* message) {
    const auto klass = env->FindClass("java/lang/IllegalStateException");
    if (klass != nullptr) env->ThrowNew(klass, message);
}
media::Handle* Handle(jlong value) {
    return reinterpret_cast<media::Handle*>(static_cast<std::uintptr_t>(value));
}
jlong HandleValue(media::Handle* value) {
    return static_cast<jlong>(reinterpret_cast<std::uintptr_t>(value));
}
template <std::size_t Size>
jlongArray LongArray(JNIEnv* env, const std::array<jlong, Size>& values) {
    const auto result = env->NewLongArray(static_cast<jsize>(Size));
    if (result != nullptr) env->SetLongArrayRegion(result, 0, Size, values.data());
    return result;
}
ScMediaLedgerEventV1 Event(jint type, jint terminal, jint drop_reason,
                           jint generation_change, jlong generation, jlong token,
                           jlong source_frame_id, jlong encoded_bytes, jlong encoded_at) {
    ScMediaLedgerEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = static_cast<std::uint32_t>(type);
    event.terminal = static_cast<std::uint32_t>(terminal);
    event.drop_reason = static_cast<std::uint32_t>(drop_reason);
    event.generation_change = static_cast<std::uint32_t>(generation_change);
    event.stream_generation = static_cast<std::uint64_t>(generation);
    event.token = static_cast<std::uint64_t>(token);
    event.source_frame_id = static_cast<std::uint64_t>(source_frame_id);
    event.encoded_bytes = static_cast<std::uint64_t>(encoded_bytes);
    event.encoded_at = static_cast<std::uint64_t>(encoded_at);
    return event;
}
jlongArray Apply(JNIEnv* env, media::Handle* handle, const ScMediaLedgerEventV1& event) {
    ScMediaLedgerOutcomeV1 outcome{};
    const auto status = media::Apply(handle, event, &outcome);
    if (status != SC_OK) { Throw(env, "Rust media ledger apply failed"); return nullptr; }
    return LongArray(env, std::array<jlong, 7>{
        outcome.type, outcome.error, outcome.terminal, outcome.drop_reason,
        static_cast<jlong>(outcome.token), static_cast<jlong>(outcome.dropped_pending),
        outcome.api_version,
    });
}
}  // namespace

extern "C" JNIEXPORT jint JNICALL
Java_com_superconnect_receiver_StandardSourceMediaLedgerNative_nativeAbiVersion(JNIEnv*, jobject) {
    return sc_android_standard_source_media_ledger_active_marker_v1();
}

extern "C" JNIEXPORT jlong JNICALL
Java_com_superconnect_receiver_StandardSourceMediaLedgerNative_nativeNew(
    JNIEnv* env, jobject, jint max_pending, jlong generation, jlong first_token) {
    if (max_pending <= 0 || generation <= 0 || first_token <= 0) {
        Throw(env, "invalid Rust media ledger config"); return 0;
    }
    media::Handle* output = nullptr;
    const auto status = media::New(max_pending, generation, first_token, &output);
    if (status != SC_OK || output == nullptr) {
        Throw(env, "Rust media ledger creation failed"); return 0;
    }
    return HandleValue(output);
}

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_StandardSourceMediaLedgerNative_nativeEncoded(
    JNIEnv* env, jobject, jlong handle, jlong generation, jlong source_frame_id,
    jlong encoded_bytes, jlong encoded_at) {
    return Apply(env, Handle(handle), Event(SC_MEDIA_LEDGER_EVENT_ENCODED, 0, 0, 0,
        generation, 0, source_frame_id, encoded_bytes, encoded_at));
}

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_StandardSourceMediaLedgerNative_nativeTerminal(
    JNIEnv* env, jobject, jlong handle, jlong generation, jlong token,
    jint terminal, jint drop_reason) {
    return Apply(env, Handle(handle), Event(SC_MEDIA_LEDGER_EVENT_TERMINAL, terminal,
        drop_reason, 0, generation, token, 0, 0, 0));
}

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_StandardSourceMediaLedgerNative_nativeDisconnect(
    JNIEnv* env, jobject, jlong handle, jlong generation) {
    return Apply(env, Handle(handle), Event(SC_MEDIA_LEDGER_EVENT_GENERATION_CHANGED,
        0, 0, SC_MEDIA_LEDGER_CHANGE_DISCONNECTED, generation, 0, 0, 0, 0));
}

extern "C" JNIEXPORT jlongArray JNICALL
Java_com_superconnect_receiver_StandardSourceMediaLedgerNative_nativeSnapshot(
    JNIEnv* env, jobject, jlong handle) {
    ScMediaLedgerSnapshotV1 snapshot{};
    const auto status = media::Snapshot(Handle(handle), &snapshot);
    if (status != SC_OK) { Throw(env, "Rust media ledger snapshot failed"); return nullptr; }
    return LongArray(env, std::array<jlong, 9>{
        snapshot.active, snapshot.faulted, static_cast<jlong>(snapshot.stream_generation),
        static_cast<jlong>(snapshot.encoded), static_cast<jlong>(snapshot.reliable_submitted),
        static_cast<jlong>(snapshot.auxiliary_submitted), static_cast<jlong>(snapshot.dropped),
        static_cast<jlong>(snapshot.pending), snapshot.api_version,
    });
}

extern "C" JNIEXPORT void JNICALL
Java_com_superconnect_receiver_StandardSourceMediaLedgerNative_nativeFree(
    JNIEnv* env, jobject, jlong handle) {
    if (media::Free(Handle(handle)) != SC_OK) Throw(env, "Rust media ledger free failed");
}
