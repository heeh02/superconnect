package com.superconnect.receiver

/** Host-testable fail-closed checks applied before copying a MediaCodec output buffer. */
internal object StandardEncoderOutputContract {
    const val MAX_ACCESS_UNIT_BYTES = 8 * 1024 * 1024

    fun requireReadable(size: Int, bufferAvailable: Boolean, partial: Boolean) {
        require(size in 0..MAX_ACCESS_UNIT_BYTES) { "invalid MediaCodec output size" }
        require(!partial) { "partial MediaCodec output is unsupported" }
        require(size == 0 || bufferAvailable) { "nonempty MediaCodec output has no buffer" }
    }
}
