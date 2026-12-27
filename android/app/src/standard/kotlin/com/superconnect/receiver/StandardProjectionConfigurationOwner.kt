package com.superconnect.receiver

import kotlin.math.roundToInt

/** Owns the active MediaProjection service lifetime across Activity configuration callbacks. */
internal class StandardProjectionConfigurationOwner {
    private var generation: ULong? = null
    private var configuration: StandardSourceVideoConfiguration? = null

    fun begin(generation: ULong, configuration: StandardSourceVideoConfiguration) {
        require(generation != 0uL)
        this.generation = generation
        this.configuration = configuration
    }

    /** Production Service.onConfigurationChanged callback: retain the active projection owner. */
    fun onConfigurationChanged(): Boolean = generation != null && configuration != null

    /** Drop duplicate calls from display + Service callbacks, including before a swap finishes.
     * Store the latest request so a rapid portrait → landscape → portrait is never lost. */
    fun observe(generation: ULong, next: StandardSourceVideoConfiguration): Boolean {
        if (this.generation != generation || configuration == next) return false
        configuration = next
        return true
    }

    fun clear() {
        generation = null
        configuration = null
    }
}

/** Normalizes actual MediaProjection content bounds without cropping or black-pixel inference. */
internal fun standardSourceCaptureConfiguration(
    rawWidth: Int,
    rawHeight: Int,
    maxLongEdge: Int = 1920,
    refreshRate: Int = 30,
): StandardSourceVideoConfiguration? {
    if (rawWidth <= 0 || rawHeight <= 0 || maxLongEdge < 16) return null
    val scale = minOf(1f, maxLongEdge.toFloat() / maxOf(rawWidth, rawHeight))
    fun even(value: Int) = ((value * scale).roundToInt().coerceAtLeast(16) / 2) * 2
    return StandardSourceVideoConfiguration(even(rawWidth), even(rawHeight), refreshRate)
}
