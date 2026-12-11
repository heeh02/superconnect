package com.superconnect.receiver

import android.graphics.SurfaceTexture
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLSurface
import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.view.Surface
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** Headless Surface consumer used only by the instrumentation encrypted-media lab. */
internal class LabDecoderSurface private constructor(
    private val ownerThread: HandlerThread,
    private val ownerHandler: Handler,
    private val resources: Resources,
) : AutoCloseable {
    val surface: Surface get() = resources.surface
    private val closed = AtomicBoolean(false)

    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        if (Looper.myLooper() === ownerThread.looper) {
            resources.releaseOnOwner()
            ownerThread.quitSafely()
            return
        }
        ownerHandler.removeCallbacksAndMessages(null)
        ownerHandler.post { resources.releaseOnOwner() }
        ownerThread.quitSafely()
        joinQuietly(ownerThread, CLOSE_TIMEOUT_MS)
    }

    private class Resources(
        val display: EGLDisplay,
        val context: EGLContext,
        val pbuffer: EGLSurface,
        val textureId: Int,
        val texture: SurfaceTexture,
        val surface: Surface,
        private val acceptingFrames: AtomicBoolean,
    ) {
        private var released = false

        fun releaseOnOwner() {
            if (released) return
            released = true
            acceptingFrames.set(false)
            releaseNative(display, context, pbuffer, textureId, texture, surface)
        }
    }

    private class Bootstrap {
        val complete = CountDownLatch(1)
        var resources: Resources? = null
        var failure: Throwable? = null
    }

    companion object {
        private const val INIT_TIMEOUT_MS = 5_000L
        private const val CLOSE_TIMEOUT_MS = 2_000L

        fun create(width: Int, height: Int): LabDecoderSurface {
            require(width > 0 && height > 0) { "decoder surface dimensions must be positive" }
            val thread = HandlerThread("sc-lab-decoder-surface")
            thread.start()
            val handler = Handler(thread.looper)
            val bootstrap = Bootstrap()
            if (!handler.post {
                    try {
                        bootstrap.resources = createResources(width, height, handler)
                    } catch (error: Throwable) {
                        bootstrap.failure = error
                    } finally {
                        bootstrap.complete.countDown()
                    }
                }) {
                thread.quitSafely()
                throw IllegalStateException("decoder surface owner rejected initialization")
            }

            val finished = try {
                bootstrap.complete.await(INIT_TIMEOUT_MS, TimeUnit.MILLISECONDS)
            } catch (interrupted: InterruptedException) {
                Thread.currentThread().interrupt()
                false
            }
            if (!finished) {
                handler.post { bootstrap.resources?.releaseOnOwner() }
                thread.quitSafely()
                joinQuietly(thread, CLOSE_TIMEOUT_MS)
                throw IllegalStateException("decoder surface initialization timed out")
            }
            bootstrap.failure?.let { failure ->
                thread.quitSafely()
                joinQuietly(thread, CLOSE_TIMEOUT_MS)
                throw failure
            }
            return LabDecoderSurface(thread, handler, checkNotNull(bootstrap.resources))
        }

        private fun createResources(width: Int, height: Int, handler: Handler): Resources {
            var display: EGLDisplay? = null
            var context: EGLContext? = null
            var pbuffer: EGLSurface? = null
            var textureId = 0
            var texture: SurfaceTexture? = null
            var surface: Surface? = null
            try {
                val createdDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
                check(createdDisplay != EGL14.EGL_NO_DISPLAY) { eglFailure("eglGetDisplay") }
                display = createdDisplay
                val version = IntArray(2)
                check(EGL14.eglInitialize(createdDisplay, version, 0, version, 1)) {
                    eglFailure("eglInitialize")
                }
                val configAttrs = intArrayOf(
                    EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
                    EGL14.EGL_SURFACE_TYPE, EGL14.EGL_PBUFFER_BIT,
                    EGL14.EGL_RED_SIZE, 8, EGL14.EGL_GREEN_SIZE, 8,
                    EGL14.EGL_BLUE_SIZE, 8, EGL14.EGL_ALPHA_SIZE, 8, EGL14.EGL_NONE,
                )
                val configs = arrayOfNulls<EGLConfig>(1)
                val count = IntArray(1)
                check(EGL14.eglChooseConfig(createdDisplay, configAttrs, 0, configs, 0, 1, count, 0)) {
                    eglFailure("eglChooseConfig")
                }
                val config = configs[0] ?: error("EGL returned no pbuffer config")
                check(EGL14.eglBindAPI(EGL14.EGL_OPENGL_ES_API)) { eglFailure("eglBindAPI") }
                val contextAttrs = intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE)
                val createdContext = EGL14.eglCreateContext(
                    createdDisplay, config, EGL14.EGL_NO_CONTEXT, contextAttrs, 0,
                )
                check(createdContext != EGL14.EGL_NO_CONTEXT) { eglFailure("eglCreateContext") }
                context = createdContext
                val pbufferAttrs = intArrayOf(EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE)
                val createdPbuffer = EGL14.eglCreatePbufferSurface(createdDisplay, config, pbufferAttrs, 0)
                check(createdPbuffer != EGL14.EGL_NO_SURFACE) { eglFailure("eglCreatePbufferSurface") }
                pbuffer = createdPbuffer
                check(EGL14.eglMakeCurrent(createdDisplay, createdPbuffer, createdPbuffer, createdContext)) {
                    eglFailure("eglMakeCurrent")
                }

                val names = IntArray(1)
                GLES20.glGenTextures(1, names, 0)
                textureId = names[0]
                check(textureId != 0) { "glGenTextures returned no texture" }
                val target = GLES11Ext.GL_TEXTURE_EXTERNAL_OES
                GLES20.glBindTexture(target, textureId)
                GLES20.glTexParameteri(target, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
                GLES20.glTexParameteri(target, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
                GLES20.glTexParameteri(target, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
                GLES20.glTexParameteri(target, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)

                val acceptingFrames = AtomicBoolean(true)
                val createdTexture = SurfaceTexture(textureId)
                texture = createdTexture
                createdTexture.setDefaultBufferSize(width, height)
                createdTexture.setOnFrameAvailableListener({ incoming ->
                    if (acceptingFrames.get()) runCatching { incoming.updateTexImage() }
                }, handler)
                val createdSurface = Surface(createdTexture)
                surface = createdSurface
                return Resources(createdDisplay, createdContext, createdPbuffer, textureId,
                    createdTexture, createdSurface, acceptingFrames)
            } catch (failure: Throwable) {
                releaseNative(display, context, pbuffer, textureId, texture, surface)
                throw failure
            }
        }

        private fun releaseNative(
            display: EGLDisplay?, context: EGLContext?, pbuffer: EGLSurface?, textureId: Int,
            texture: SurfaceTexture?, surface: Surface?,
        ) {
            surface?.let { runCatching { it.release() } }
            texture?.let {
                runCatching { it.setOnFrameAvailableListener(null) }
                runCatching { it.release() }
            }
            if (textureId != 0) runCatching { GLES20.glDeleteTextures(1, intArrayOf(textureId), 0) }
            display?.let { active ->
                runCatching { EGL14.eglMakeCurrent(active, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT) }
                pbuffer?.let { runCatching { EGL14.eglDestroySurface(active, it) } }
                context?.let { runCatching { EGL14.eglDestroyContext(active, it) } }
                runCatching { EGL14.eglTerminate(active) }
            }
        }

        private fun eglFailure(stage: String) =
            IllegalStateException("$stage failed (EGL error 0x${EGL14.eglGetError().toString(16)})")

        private fun joinQuietly(thread: Thread, timeoutMs: Long) {
            try {
                thread.join(timeoutMs)
            } catch (interrupted: InterruptedException) {
                Thread.currentThread().interrupt()
            }
        }
    }
}
