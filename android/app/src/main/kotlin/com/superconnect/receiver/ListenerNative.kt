package com.superconnect.receiver

/** JNI declarations for the portable Rust receiver-listener lifecycle reducer. */
internal object ListenerNative {
    init {
        val explicit = System.getProperty("superconnect.wire.library")
        if (explicit.isNullOrBlank()) System.loadLibrary("superconnect_wire") else System.load(explicit)
        check(nativeAbiVersion() == 1) { "unsupported Superconnect listener lifecycle ABI" }
    }

    external fun nativeAbiVersion(): Int
    external fun nativeNew(retryDelaysMs: LongArray): Long
    external fun nativeApply(
        handle: Long,
        type: Int,
        route: Int,
        endpointGeneration: Long,
        attemptId: Long,
        timerToken: Long,
    ): LongArray
    external fun nativeSnapshot(handle: Long): LongArray
    external fun nativeFree(handle: Long)
}
