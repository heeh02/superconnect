package com.superconnect.receiver

/** Ordered, retryable codec/surface teardown. References clear only after proven release. */
internal class StandardProjectionEncoderResources<C : Any, S : Any>(
    private val stopCodec: (C) -> Unit,
    private val releaseCodec: (C) -> Unit,
    private val releaseSurface: (S) -> Unit,
) : AutoCloseable {
    private var codec: C? = null
    private var surface: S? = null
    private var codecStarted = false
    private var codecStopped = false

    @Synchronized fun install(createdCodec: C, createdSurface: S?) {
        check(codec == null && surface == null)
        codec = createdCodec
        surface = createdSurface
        codecStopped = false
        codecStarted = false
    }

    @Synchronized fun updateSurface(createdSurface: S) {
        check(codec != null && surface == null)
        surface = createdSurface
    }

    @Synchronized fun started() {
        check(codec != null && !codecStarted)
        codecStarted = true
    }

    @Synchronized fun closeAndReport(): Boolean {
        codec?.let { active ->
            if (codecStarted && !codecStopped) {
                if (runCatching { stopCodec(active) }.isFailure) return false
                codecStopped = true
            }
            if (runCatching { releaseCodec(active) }.isFailure) return false
            codec = null
        }
        surface?.let { active ->
            if (runCatching { releaseSurface(active) }.isFailure) return false
            surface = null
        }
        return true
    }

    @Synchronized fun isDrained(): Boolean = codec == null && surface == null

    override fun close() { check(closeAndReport()) { "encoder resources did not drain" } }
}
