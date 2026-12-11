package com.superconnect.receiver

/** JNI boundary for the mandatory portable Rust receiver-progress reducer. */
internal object ReceiverProgressNative {
    init {
        val explicit = System.getProperty("superconnect.wire.library")
        if (explicit.isNullOrBlank()) System.loadLibrary("superconnect_wire") else System.load(explicit)
        check(nativeAbiVersion() == 1) { "unsupported Superconnect receiver progress ABI" }
    }

    external fun nativeAbiVersion(): Int
    external fun nativeNew(maxTrackedFrames: Int, sessionGeneration: Long, startedAtUs: Long): Long
    external fun nativeApply(
        handle: Long,
        type: Int,
        anchor: Boolean,
        fatalReason: Int,
        sessionGeneration: Long,
        sourceFrameId: Long,
        observedAtUs: Long,
    ): LongArray
    external fun nativeSnapshot(handle: Long, observedAtUs: Long): LongArray
    external fun nativeEncodeWire(record: LongArray): ByteArray?
    external fun nativeDecodeWire(source: ByteArray): LongArray?
    external fun nativeEncodeKeyframeRequest(reason: Int): ByteArray?
    external fun nativeDecodeKeyframeRequest(source: ByteArray): Int
    external fun nativeEncodeVideoConfig(record: IntArray): ByteArray?
    external fun nativeDecodeVideoConfig(source: ByteArray): IntArray?
    external fun nativeFree(handle: Long)
}
