package com.superconnect.receiver

import android.app.Activity
import android.content.Context
import android.view.inputmethod.InputMethodManager

/** Owns the soft-keyboard toggle effect used by the receiver control panel. */
internal class ReceiverKeyboardController(private val activity: Activity) {
    private var shown = false

    fun toggle(ime: ImeCatcher?) {
        val input = ime ?: return
        val manager = activity.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
        if (shown) {
            manager.hideSoftInputFromWindow(input.windowToken, 0)
            input.clearFocus()
        } else {
            input.requestFocus()
            manager.showSoftInput(input, InputMethodManager.SHOW_IMPLICIT)
        }
        shown = !shown
    }
}
