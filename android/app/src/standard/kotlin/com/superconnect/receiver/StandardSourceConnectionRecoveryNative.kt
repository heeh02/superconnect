package com.superconnect.receiver

/** Standard JNI access to the shared Rust ScConnectionRecovery reducer. */
internal object StandardSourceConnectionRecoveryNative {
    init {
        val explicit = System.getProperty("superconnect.wire.library")
        if (explicit.isNullOrBlank()) System.loadLibrary("superconnect_wire") else System.load(explicit)
        check(nativeAbiVersion() == 1) { "unsupported connection recovery ABI" }
    }

    external fun nativeAbiVersion(): Int
    external fun nativeNew(firstRequestId: Long): Long
    external fun nativeApply(
        handle: Long,
        type: Int,
        value: Int,
        generation: Long,
        endpointId: Long,
        attemptId: Long,
        timerToken: Long,
        sessionGeneration: Long,
    ): LongArray
    external fun nativeSnapshot(handle: Long): LongArray
    external fun nativeFree(handle: Long)
}
