package com.superconnect.receiver

import android.content.Context
import android.graphics.Point
import android.hardware.display.DisplayManager
import android.os.Build
import android.os.Handler
import android.view.Display
import android.view.WindowManager

/** Full display bounds remain independent of the sender Activity's own window or IME. */
internal class StandardCaptureDisplay(private val context: Context) {
    private val manager = checkNotNull(context.getSystemService(DisplayManager::class.java))

    @Suppress("DEPRECATION")
    fun size(): Point {
        val display = manager.getDisplay(Display.DEFAULT_DISPLAY)
        if (display != null) {
            if (Build.VERSION.SDK_INT >= 30) {
                val bounds = runCatching {
                    context.createDisplayContext(display)
                        .createWindowContext(WindowManager.LayoutParams.TYPE_APPLICATION, null)
                        .getSystemService(WindowManager::class.java)?.maximumWindowMetrics?.bounds
                }.getOrNull()
                if (bounds != null && !bounds.isEmpty) return Point(bounds.width(), bounds.height())
            }
            val size = Point()
            display.getRealSize(size)
            if (size.x > 0 && size.y > 0) return size
        }
        val metrics = context.resources.displayMetrics
        return Point(metrics.widthPixels, metrics.heightPixels)
    }

    /** Before API 34 the full display is the capture region and no content callback exists. */
    fun observeLegacy(handler: Handler, stack: StandardProjectionResourceStack, resize: (Int, Int) -> Unit) {
        if (Build.VERSION.SDK_INT >= 34) return
        val listener = object : DisplayManager.DisplayListener {
            override fun onDisplayAdded(displayId: Int) = Unit
            override fun onDisplayRemoved(displayId: Int) = Unit
            override fun onDisplayChanged(displayId: Int) {
                if (displayId != Display.DEFAULT_DISPLAY) return
                val size = size()
                resize(size.x, size.y)
            }
        }
        manager.registerDisplayListener(listener, handler)
        check(stack.own { manager.unregisterDisplayListener(listener) })
    }
}
