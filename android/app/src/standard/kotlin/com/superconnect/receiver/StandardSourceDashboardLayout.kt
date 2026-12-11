package com.superconnect.receiver

import kotlin.math.min
import kotlin.math.roundToInt

/** Value-only responsive geometry for the Standard source dashboard. */
internal data class StandardSourceDashboardLayout(
    val contentWidthPx: Int,
    val cardWidthPx: Int,
    val columnCount: Int,
    val horizontalMarginPx: Int,
    val cardGapPx: Int,
    val bodyMaxHeightPx: Int,
)

internal fun standardSourceDashboardLayout(
    viewportWidthPx: Int,
    viewportHeightPx: Int,
    density: Float,
): StandardSourceDashboardLayout {
    require(viewportWidthPx > 0 && viewportHeightPx > 0)
    require(density.isFinite() && density > 0f)

    fun px(dp: Int): Int = (dp * density).roundToInt()
    val margin = px(SuperconnectTheme.padding)
    val gap = px(SuperconnectTheme.gap)
    val available = (viewportWidthPx - margin * 2).coerceAtLeast(1)
    val contentWidth = min(available, px(MAX_CONTENT_WIDTH_DP))
    val columns = if (contentWidth >= px(MIN_CARD_WIDTH_DP) * 2 + gap) 2 else 1
    val cardWidth = if (columns == 2) (contentWidth - gap) / 2 else contentWidth
    return StandardSourceDashboardLayout(
        contentWidthPx = contentWidth,
        cardWidthPx = cardWidth,
        columnCount = columns,
        horizontalMarginPx = margin,
        cardGapPx = gap,
        bodyMaxHeightPx = (viewportHeightPx - margin * 2).coerceAtLeast(1),
    )
}

private const val MAX_CONTENT_WIDTH_DP = 1_040
private const val MIN_CARD_WIDTH_DP = 300
