package com.superconnect.receiver

import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.widget.FrameLayout

/** Standard touch mirror. It never consumes input; the shared InputRouter remains authoritative. */
internal class StandardLocalInkFeedback : LocalInputFeedback {
    private var overlay: InkOverlay? = null
    private var pointerId = NO_POINTER

    override fun attach(root: FrameLayout, stallProvider: () -> Boolean) {
        check(overlay == null) { "local ink feedback already attached" }
        val view = InkOverlay(root.context)
        view.stallProvider = stallProvider
        overlay = view
        root.addView(view, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT))
    }

    override fun onTouch(
        event: MotionEvent,
        enabled: Boolean,
        fingerAsPen: Boolean,
        drawingMode: Boolean,
        videoBounds: View,
    ) {
        val view = overlay ?: return
        if (!enabled || !(drawingMode || fingerAsPen)) {
            endStroke()
            return
        }
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN, MotionEvent.ACTION_POINTER_DOWN -> {
                if (pointerId != NO_POINTER) return
                val index = event.actionIndex
                if (isInkPointer(event, index, fingerAsPen)) {
                    pointerId = event.getPointerId(index)
                    view.startStroke(clampX(event.getX(index), videoBounds), clampY(event.getY(index), videoBounds))
                }
            }
            MotionEvent.ACTION_MOVE -> {
                if (pointerId == NO_POINTER) return
                val index = event.findPointerIndex(pointerId)
                if (index < 0) return
                for (history in 0 until event.historySize) {
                    view.addPoint(
                        clampX(event.getHistoricalX(index, history), videoBounds),
                        clampY(event.getHistoricalY(index, history), videoBounds),
                    )
                }
                view.addPoint(clampX(event.getX(index), videoBounds), clampY(event.getY(index), videoBounds))
            }
            MotionEvent.ACTION_POINTER_UP -> {
                if (pointerId != NO_POINTER && event.getPointerId(event.actionIndex) == pointerId) endStroke()
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> endStroke()
        }
    }

    override fun endStroke() {
        if (pointerId != NO_POINTER) overlay?.endStroke()
        pointerId = NO_POINTER
    }

    override fun clear() {
        overlay?.clearAll()
        pointerId = NO_POINTER
    }

    private fun clampX(x: Float, bounds: View): Float = clamp(x, bounds.left.toFloat(), (bounds.left + bounds.width).toFloat())
    private fun clampY(y: Float, bounds: View): Float = clamp(y, bounds.top.toFloat(), (bounds.top + bounds.height).toFloat())

    private fun clamp(value: Float, minimum: Float, maximum: Float): Float =
        if (maximum >= minimum) value.coerceIn(minimum, maximum) else minimum

    private fun isInkPointer(event: MotionEvent, index: Int, fingerAsPen: Boolean): Boolean {
        if (fingerAsPen) return true
        val tool = event.getToolType(index)
        return tool == MotionEvent.TOOL_TYPE_STYLUS || tool == MotionEvent.TOOL_TYPE_ERASER
    }

    private companion object {
        const val NO_POINTER = -1
    }
}
