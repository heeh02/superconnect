package com.superconnect.receiver

fun main() {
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

    println("android_receiver_chrome_layout_ok")
}
