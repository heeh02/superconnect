package com.superconnect.receiver

/** JNI boundary for the mandatory portable Rust receiver-presentation reducer. */
internal object ReceiverPresentationNative {
    init {
        val explicit = System.getProperty("superconnect.wire.library")
        if (explicit.isNullOrBlank()) System.loadLibrary("superconnect_wire") else System.load(explicit)
        check(nativeAbiVersion() == 1) { "unsupported Superconnect receiver presentation ABI" }
    }

    external fun nativeAbiVersion(): Int
    external fun nativeNew(inputReturnSupported: Boolean): Long
    external fun nativeApply(
        handle: Long,
        type: Int,
        reason: Int,
        first: Int,
        second: Int,
        third: Int,
        flags: Int,
        generation: Long,
        revision: Long,
    ): LongArray
    external fun nativeSnapshot(handle: Long): LongArray
    external fun nativeFree(handle: Long)
}
