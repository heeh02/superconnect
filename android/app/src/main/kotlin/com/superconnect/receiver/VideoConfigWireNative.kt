package com.superconnect.receiver

internal data class CanonicalVideoConfig(
    val width: Int,
    val height: Int,
    val refreshRate: Int,
    val lowLatency: Boolean,
)

/** Thin projection over the canonical Rust video_config CONTROL codec. */
internal object VideoConfigWireNative {
    private const val CODEC_H264 = 1
    private const val HDR_OFF = 1

    fun encode(value: CanonicalVideoConfig): ByteArray? =
        ReceiverProgressNative.nativeEncodeVideoConfig(intArrayOf(
            CODEC_H264, HDR_OFF, value.width, value.height, value.refreshRate,
            if (value.lowLatency) 1 else 0,
        ))

    fun decode(wire: ByteArray): CanonicalVideoConfig? {
        val record = ReceiverProgressNative.nativeDecodeVideoConfig(wire) ?: return null
        if (record.size != 6 || record[0] != CODEC_H264 || record[1] != HDR_OFF ||
            record[5] !in 0..1) return null
        return CanonicalVideoConfig(
            width = record[2], height = record[3], refreshRate = record[4],
            lowLatency = record[5] == 1,
        )
    }
}
