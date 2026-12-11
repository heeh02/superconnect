package com.superconnect.receiver

/** Host-only stand-in for the Android/Huawei SDK bridge excluded from plain kotlinc fixtures. */
internal class HuaweiAppGalleryIapBridge(@Suppress("UNUSED_PARAMETER") activity: Any?) : AppGalleryIapBridge {
    override fun purchase(
        productId: String,
        developerPayload: String,
        complete: (Result<Unit>) -> Unit,
    ) = complete(Result.failure<Unit>(UnsupportedOperationException("Huawei IAP host stub")))

    override fun parsePurchaseResult(
        data: Any,
        developerPayload: String,
    ): AppGalleryPurchaseResult = AppGalleryPurchaseResult.NotCompleted

    override fun restore(
        developerPayload: String,
        complete: (Result<List<AppGalleryPurchaseReference>>) -> Unit,
    ) = complete(Result.success(emptyList()))

    companion object { const val PURCHASE_REQUEST_CODE: Int = 0x5343 }
}
