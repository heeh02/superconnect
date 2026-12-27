package com.superconnect.receiver

/**
 * Conservative defaults for the generic Android receiver. Android codec names alone do not describe
 * every vendor decoder's supported profile or level, so the common path uses the broadly interoperable
 * H.264/60fps baseline. Optional product policies are supplied outside this common compatibility layer.
 */
object AndroidVideoCompatibility {
    private const val MIN_INPUT_BYTES = 2 * 1024 * 1024
    private const val MAX_INPUT_BYTES = 16 * 1024 * 1024

    fun advertisedCodecs(): List<String> = listOf("h264")

    fun advertisedRefreshRate(panelHz: Float): Float =
        if (panelHz.isFinite() && panelHz >= 30f) minOf(panelHz, 60f) else 60f

    /** Give vendor codecs enough room for an inline SPS/PPS + IDR access unit. The value is advisory,
     *  bounded to avoid pathological allocations, and remains below one raw YUV frame for common sizes. */
    fun suggestedMaxInputSize(width: Int, height: Int): Int {
        val pixels = width.coerceAtLeast(1).toLong() * height.coerceAtLeast(1).toLong()
        return (pixels.coerceAtMost(MAX_INPUT_BYTES.toLong()) * 3L / 2L).coerceIn(MIN_INPUT_BYTES.toLong(), MAX_INPUT_BYTES.toLong()).toInt()
    }
}
