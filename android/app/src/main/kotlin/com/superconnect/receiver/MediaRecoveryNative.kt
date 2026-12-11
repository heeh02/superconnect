package com.superconnect.receiver

/** JNI boundary for Rust's canonical media-recovery reducer and reliable-anchor wire codec. */
internal object MediaRecoveryNative {
    init {
        val explicit = System.getProperty("superconnect.wire.library")
        if (explicit.isNullOrBlank()) System.loadLibrary("superconnect_wire") else System.load(explicit)
        check(nativeAbiVersion() == 1) { "unsupported Superconnect media recovery ABI" }
    }

    external fun nativeAbiVersion(): Int
    external fun nativeNew(
        generation: Long, maxAttempts: Int, firstRecoveryId: Long, firstTimerId: Long,
    ): Long
    external fun nativeApply(
        handle: Long, type: Int, generation: Long, recoveryId: Long, timerId: Long,
        sourceFrameId: Long,
    ): LongArray
    external fun nativeSnapshot(handle: Long): LongArray
    external fun nativeEncodeWire(
        type: Int, generation: Long, recoveryId: Long, sourceFrameId: Long,
    ): ByteArray?
    external fun nativeDecodeWire(source: ByteArray, expectedType: Int): LongArray?
    external fun nativeFree(handle: Long)

    fun encode(type: MediaRecoveryWireType, identity: MediaRecoveryIdentity): ByteArray? =
        nativeEncodeWire(type.nativeValue, identity.generation, identity.recoveryId, identity.sourceFrameId)

    fun decode(source: ByteArray, expected: MediaRecoveryWireType): MediaRecoveryIdentity? {
        val value = nativeDecodeWire(source, expected.nativeValue) ?: return null
        if (value.size != 5 || value[0] != expected.nativeValue.toLong() || value[4] != 1L) return null
        return MediaRecoveryIdentity(value[1], value[2], value[3])
            .takeIf { it.generation != 0L && it.recoveryId != 0L &&
                it.sourceFrameId in 1..0xffff_ffffL }
    }
}

internal enum class MediaRecoveryWireType(val nativeValue: Int) {
    Anchor(1), Accepted(2), Output(3),
}

internal data class MediaRecoveryIdentity(
    val generation: Long,
    val recoveryId: Long,
    val sourceFrameId: Long,
) {
    init {
        require(generation != 0L && recoveryId != 0L && sourceFrameId in 1..0xffff_ffffL)
    }
}
