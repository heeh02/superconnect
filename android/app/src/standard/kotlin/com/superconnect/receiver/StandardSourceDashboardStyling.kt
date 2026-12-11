package com.superconnect.receiver

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.drawable.GradientDrawable
import android.widget.Button
import android.widget.EditText

/** Local button and endpoint styles for the Standard source page. */
internal fun Button.primarySourceButton(minHeightDp: Int = SuperconnectTheme.controlMinHeight) {
    isAllCaps = false
    setTextColor(0xFFFFFFFF.toInt())
    background = sourceRounded(context, SuperconnectTheme.accent, SuperconnectTheme.accent)
    minHeight = sourceDp(context, minHeightDp)
    minWidth = 0
    alpha = 1f
    elevation = 0f
    stateListAnimator = null
}

internal fun Button.secondarySourceButton(minHeightDp: Int = SuperconnectTheme.controlMinHeight) {
    isAllCaps = false
    setTextColor(SuperconnectTheme.primaryText)
    background = sourceRounded(context, SuperconnectTheme.surface, SuperconnectTheme.outline)
    minHeight = sourceDp(context, minHeightDp)
    minWidth = 0
    alpha = 1f
    elevation = 0f
    stateListAnimator = null
}

internal fun Button.stopSourceButton() {
    isAllCaps = false
    setTextColor(SuperconnectTheme.accent)
    background = sourceRounded(context, SuperconnectTheme.surface, SuperconnectTheme.accent)
    minHeight = sourceDp(context, SuperconnectTheme.controlMinHeight)
    minWidth = 0
    alpha = 1f
    elevation = 0f
    stateListAnimator = null
}

internal fun Button.disabledSourceButton() {
    secondarySourceButton()
    setTextColor(SuperconnectTheme.secondaryText)
    alpha = 0.72f
}

internal fun Button.sourceConnectionButton(state: StandardSourceConnectionState) {
    if (state in setOf(
            StandardSourceConnectionState.Dialing,
            StandardSourceConnectionState.Authenticating,
            StandardSourceConnectionState.Negotiating,
            StandardSourceConnectionState.Recovering,
            StandardSourceConnectionState.Ready,
            StandardSourceConnectionState.Streaming,
        )) stopSourceButton() else primarySourceButton()
}

internal fun Button.sourceProjectionButton(enabled: Boolean) {
    if (enabled) primarySourceButton() else disabledSourceButton()
}

internal fun EditText.sourceEndpointInput(hintText: String, description: String) {
    hint = hintText
    contentDescription = description
    setTextColor(SuperconnectTheme.primaryText)
    setHintTextColor(SuperconnectTheme.secondaryText)
    textSize = SuperconnectTheme.bodyMobileSize
    backgroundTintList = ColorStateList(
        arrayOf(intArrayOf(android.R.attr.state_focused), intArrayOf()),
        intArrayOf(SuperconnectTheme.accent, SuperconnectTheme.outline),
    )
}

private fun sourceRounded(context: Context, fill: Int, stroke: Int) = GradientDrawable().apply {
    cornerRadius = sourceDp(context, SuperconnectTheme.radius).toFloat()
    setColor(fill)
    setStroke(sourceDp(context, 1), stroke)
}

private fun sourceDp(context: Context, value: Int): Int =
    (value * context.resources.displayMetrics.density).toInt()
