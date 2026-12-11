package com.superconnect.receiver

/** Exact JNI projection of the platform-neutral `ScInputOwnership` ABI. */
internal object InputOwnershipNative {
    external fun nativeAbiVersion(): Int
    external fun nativeNew(firstActionId: Long): Long
    external fun nativeApply(
        handle: Long,
        type: Int,
        value: Int,
        generation: Long,
        sequence: Long,
        driverOperationId: Long,
        remoteResetId: Long,
    ): LongArray
    external fun nativeSnapshot(handle: Long): LongArray
    external fun nativeEncodeInputReset(reason: String): ByteArray?
    external fun nativeDecodeInputReset(source: ByteArray): String?
    external fun nativeFree(handle: Long)

    init {
        val explicit = System.getProperty("superconnect.wire.library")
        if (explicit.isNullOrBlank()) System.loadLibrary("superconnect_wire") else System.load(explicit)
        check(nativeAbiVersion() == 1) { "Rust input ownership ABI version mismatch" }
    }
}
