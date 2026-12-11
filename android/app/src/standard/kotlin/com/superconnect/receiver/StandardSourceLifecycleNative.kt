package com.superconnect.receiver

/** Standard JNI boundary backed by the sole native product library. */
internal object StandardSourceLifecycleNative {
    init {
        val explicit = System.getProperty("superconnect.wire.library")
        if (explicit.isNullOrBlank()) System.loadLibrary("superconnect_wire") else System.load(explicit)
        check(nativeAbiVersion() == 1) { "unsupported Superconnect source lifecycle ABI" }
    }

    external fun nativeAbiVersion(): Int
    external fun nativeNew(firstGenerationBits: Long): Long
    external fun nativeApply(handle: Long, type: Int, generationBits: Long): LongArray
    external fun nativeAcceptsCallback(handle: Long, generationBits: Long): Boolean
    external fun nativeSnapshot(handle: Long): LongArray
    external fun nativeFree(handle: Long)
}
