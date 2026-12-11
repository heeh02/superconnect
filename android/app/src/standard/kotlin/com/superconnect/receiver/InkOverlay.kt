package com.superconnect.receiver

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.os.SystemClock
import android.view.View

/** Standard-product predictive local ink feedback. It never sends or consumes an input event. */
internal class InkOverlay(context: Context) : View(context) {
    private class Pt(val x: Float, val y: Float, val timeMs: Long, val pausedAtBirthMs: Long)

    private val strokes = ArrayList<ArrayList<Pt>>()
    private var current: ArrayList<Pt>? = null
    var stallProvider: () -> Boolean = { false }
    private var accumulatedPausedMs = 0L
    private var stallStartMs = 0L

    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.rgb(150, 162, 178)
        style = Paint.Style.STROKE
        strokeWidth = 4f * resources.displayMetrics.density
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }

    init {
        isClickable = false
        isFocusable = false
    }

    private fun pausedNow(): Long {
        val now = SystemClock.uptimeMillis()
        if (stallProvider()) {
            if (stallStartMs == 0L) stallStartMs = now
        } else if (stallStartMs != 0L) {
            accumulatedPausedMs += now - stallStartMs
            stallStartMs = 0L
        }
        return accumulatedPausedMs + if (stallStartMs != 0L) now - stallStartMs else 0L
    }

    fun startStroke(x: Float, y: Float) {
        val stroke = ArrayList<Pt>(64)
        stroke.add(Pt(x, y, SystemClock.uptimeMillis(), pausedNow()))
        strokes.add(stroke)
        current = stroke
        while (strokes.size > MAX_STROKES) strokes.removeAt(0)
        postInvalidateOnAnimation()
    }

    fun addPoint(x: Float, y: Float) {
        (current ?: return).add(Pt(x, y, SystemClock.uptimeMillis(), pausedNow()))
        postInvalidateOnAnimation()
    }

    fun endStroke() {
        current = null
    }

    fun clearAll() {
        strokes.clear()
        current = null
        postInvalidateOnAnimation()
    }

    override fun onDraw(canvas: Canvas) {
        val now = SystemClock.uptimeMillis()
        val paused = pausedNow()
        fun age(point: Pt): Long = (now - point.timeMs) - (paused - point.pausedAtBirthMs)

        var anyLive = false
        val iterator = strokes.iterator()
        while (iterator.hasNext()) {
            val stroke = iterator.next()
            if (stroke !== current && stroke.isNotEmpty() && age(stroke.last()) > FADE_MS) {
                iterator.remove()
                continue
            }
            for (index in 1 until stroke.size) {
                val from = stroke[index - 1]
                val to = stroke[index]
                val pointAge = age(to)
                if (pointAge > FADE_MS) continue
                paint.alpha = (180f * (1f - pointAge.toFloat() / FADE_MS)).toInt().coerceIn(0, 255)
                if (paint.alpha <= 0) continue
                canvas.drawLine(from.x, from.y, to.x, to.y, paint)
                anyLive = true
            }
        }
        if (anyLive || stallProvider()) postInvalidateOnAnimation()
    }

    private companion object {
        const val FADE_MS = 260L
        const val MAX_STROKES = 64
    }
}
