package com.superconnect.receiver

import android.app.Activity
import android.content.Context
import android.view.inputmethod.InputMethodManager

/** Owns the soft-keyboard toggle effect used by the receiver control panel. */
internal class ReceiverKeyboardController(private val activity: Activity) {
    private var shown = false

    fun hide(ime: ImeCatcher?) {
        if (!shown || ime == null) return
        val manager = activity.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
        manager.hideSoftInputFromWindow(ime.windowToken, 0)
        ime.clearFocus()
        ime.isFocusableInTouchMode = false
        ime.isFocusable = false
        shown = false
    }

    fun toggle(ime: ImeCatcher?) {
        val input = ime ?: return
        if (shown) return hide(input)
        val manager = activity.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
        input.isFocusableInTouchMode = true
        input.isFocusable = true
        if (!input.requestFocus()) return
        manager.showSoftInput(input, InputMethodManager.SHOW_IMPLICIT)
        shown = true
    }
}
