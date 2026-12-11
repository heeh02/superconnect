#include "AndroidWireBridge.h"

#include <jni.h>

#include <cstdint>

extern "C" __attribute__((visibility("default"))) std::uint32_t
sc_android_standard_source_session_active_marker_v1() {
    return sc_android_wire_active_marker_v1();
}

extern "C" JNIEXPORT jint JNICALL
Java_com_superconnect_receiver_StandardSourceSessionNative_nativeMarker(JNIEnv*, jobject) {
    return static_cast<jint>(sc_android_standard_source_session_active_marker_v1());
}
