package com.superconnect.receiver

import kotlin.math.min
import kotlin.math.roundToInt

/** Value-only responsive geometry for receiver chrome shared by both Android products. */
internal data class ReceiverChromeLayout(
    val controlPanelWidthPx: Int,
    val controlPanelMaxHeightPx: Int,
    val firstRunHintWidthPx: Int,
    val horizontalMarginPx: Int,
)

internal data class ReceiverPreviewLayout(val widthPx: Int, val heightPx: Int)

/** A deliberately scaled preview: large enough to inspect, visibly distinct from fullscreen. */
internal fun receiverPreviewLayout(
    viewportWidthPx: Int,
    viewportHeightPx: Int,
    density: Float,
    videoWidth: Int,
    videoHeight: Int,
): ReceiverPreviewLayout {
    require(viewportWidthPx > 0 && viewportHeightPx > 0)
    require(density.isFinite() && density > 0f)
    val aspect = if (videoWidth > 0 && videoHeight > 0) {
        videoWidth.toFloat() / videoHeight
    } else {
        ReceiverDisplayModeContract.defaultPreviewAspect
    }
    val margin = (SuperconnectTheme.padding * density).roundToInt()
    val maxWidth = min(
        (viewportWidthPx * ReceiverDisplayModeContract.previewMaxWidthFraction).roundToInt(),
        viewportWidthPx - margin * 2,
    ).coerceAtLeast(1)
    val maxHeight = min(
        (viewportHeightPx * ReceiverDisplayModeContract.previewMaxHeightFraction).roundToInt(),
        viewportHeightPx - margin * 2,
    ).coerceAtLeast(1)
    var width = maxWidth
    var height = (width / aspect).roundToInt().coerceAtLeast(1)
    if (height > maxHeight) {
        height = maxHeight
        width = (height * aspect).roundToInt().coerceAtLeast(1)
    }
    return ReceiverPreviewLayout(width.coerceAtMost(maxWidth), height.coerceAtMost(maxHeight))
}

internal fun receiverChromeLayout(
    viewportWidthPx: Int,
    viewportHeightPx: Int,
    density: Float,
): ReceiverChromeLayout {
    require(viewportWidthPx > 0 && viewportHeightPx > 0)
    require(density.isFinite() && density > 0f)

    fun px(dp: Int): Int = (dp * density).roundToInt()
    val margin = px(SuperconnectTheme.padding)
    val availableWidth = (viewportWidthPx - margin * 2).coerceAtLeast(1)
    return ReceiverChromeLayout(
        controlPanelWidthPx = min(px(CONTROL_PANEL_WIDTH_DP), availableWidth),
        controlPanelMaxHeightPx = (viewportHeightPx * CONTROL_PANEL_HEIGHT_FRACTION)
            .toInt().coerceAtLeast(1),
        firstRunHintWidthPx = min(px(FIRST_RUN_HINT_WIDTH_DP), availableWidth),
        horizontalMarginPx = margin,
    )
}

private const val CONTROL_PANEL_WIDTH_DP = 360
private const val FIRST_RUN_HINT_WIDTH_DP = 420
private const val CONTROL_PANEL_HEIGHT_FRACTION = 0.74f
