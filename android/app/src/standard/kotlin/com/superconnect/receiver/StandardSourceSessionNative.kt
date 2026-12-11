package com.superconnect.receiver

/** Standard-product JNI edge backed by the sole native library. */
internal object StandardSourceSessionNative {
    external fun nativeMarker(): Int

    init {
        val explicit = System.getProperty("superconnect.wire.library")
        if (explicit.isNullOrBlank()) System.loadLibrary("superconnect_wire") else System.load(explicit)
        check(nativeMarker() == 1) { "Standard source session native composition is unavailable" }
    }
}
