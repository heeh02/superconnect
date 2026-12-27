package com.superconnect.receiver

import kotlin.math.pow

private fun luminance(color: Int): Double {
    check(color ushr 24 == 255)
    fun linear(shift: Int): Double {
        val value = ((color ushr shift) and 255) / 255.0
        return if (value <= 0.04045) value / 12.92 else ((value + 0.055) / 1.055).pow(2.4)
    }
    return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
}

private fun contrast(first: Int, second: Int): Double {
    val a = luminance(first)
    val b = luminance(second)
    return (maxOf(a, b) + 0.05) / (minOf(a, b) + 0.05)
}

private fun checkSystemColors() = with(SuperconnectTheme) {
    val day = canvas
    val backdrop = videoBackdrop
    for (night in listOf(false, true, false)) {
        selectNightMode(night)
        check(if (night) luminance(canvas) < 0.1 else canvas == day && luminance(canvas) > 0.8)
        check(videoBackdrop == backdrop)
        val button = contrast(onAccent, accent)
        val copy = listOf(primaryText, secondaryText, supportText, tertiaryText, accent)
            .minOf { minOf(contrast(it, canvas), contrast(it, surface)) }
        check(button >= 4.5 && copy >= 4.5)
        println("Android palette night=$night onAccent=$button minimumText=$copy")
    }
}

fun main() {
    checkSystemColors()
    check(SuperconnectTheme.radius == 16)
    check(SuperconnectTheme.radiusLarge == 22)
    check(SuperconnectTheme.gap == 12)
    check(SuperconnectTheme.padding == 16)
    check(SuperconnectTheme.titleSize == 30f)
    check(SuperconnectTheme.headingSize == 20f)
    check(SuperconnectTheme.bodySize == 15f)
    check(SuperconnectTheme.smallSize == 13f)
    check(SuperconnectTheme.captionSize == 12f)

    val compact = receiverChromeLayout(viewportWidthPx = 320, viewportHeightPx = 640, density = 1f)
    check(compact.controlPanelWidthPx == 288)
    check(compact.firstRunHintWidthPx == 288)
    check(compact.controlPanelMaxHeightPx == 473)

    val regular = receiverChromeLayout(viewportWidthPx = 800, viewportHeightPx = 1000, density = 1f)
    check(regular.controlPanelWidthPx == 360)
    check(regular.firstRunHintWidthPx == 420)
    check(regular.horizontalMarginPx == 16)

    val denseCompact = receiverChromeLayout(
        viewportWidthPx = 600,
        viewportHeightPx = 1200,
        density = 2f,
    )
    check(denseCompact.controlPanelWidthPx == 536)
    check(denseCompact.firstRunHintWidthPx == 536)
    check(denseCompact.horizontalMarginPx == 32)

    val landscapePreview = receiverPreviewLayout(2800, 1260, 1f, 2800, 1260)
    check(landscapePreview.widthPx < 2800 * 0.8)
    check(landscapePreview.heightPx <= 1260 * 0.72 + 1)
    check(kotlin.math.abs(
        landscapePreview.widthPx.toFloat() / landscapePreview.heightPx - 2800f / 1260f
    ) < 0.01f)

    val portraitPreview = receiverPreviewLayout(1260, 2800, 1f, 2800, 1260)
    check(portraitPreview.widthPx < 1260 * 0.8)
    check(portraitPreview.heightPx < 2800 * 0.5)

    val fallbackPreview = receiverPreviewLayout(800, 1000, 1f, 0, 0)
    check(kotlin.math.abs(
        fallbackPreview.widthPx.toFloat() / fallbackPreview.heightPx - 1.6f
    ) < 0.01f)

    val narrow = receiverPreviewControls(320, 640, 1f, ReceiverPreviewLayout(100, 440))
    check(narrow.widthPx == 296 && narrow.heightPx == 560)
    val wide = receiverPreviewControls(640, 320, 1f, ReceiverPreviewLayout(480, 90))
    check(wide.widthPx == 480 && wide.heightPx == 210)
    val phone = receiverPreviewControls(1080, 2340, 2.75f, ReceiverPreviewLayout(842, 632))
    check(phone.widthPx == 880 && phone.heightPx == 962)
    val tiny = receiverPreviewControls(8, 8, 1f, ReceiverPreviewLayout(1, 1))
    check(tiny == ReceiverPreviewLayout(1, 1))

    println("android_receiver_chrome_layout_ok")
}
