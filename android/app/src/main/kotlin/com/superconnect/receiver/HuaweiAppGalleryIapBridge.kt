package com.superconnect.receiver

import android.app.Activity
import android.content.Intent
import com.huawei.hms.iap.Iap
import com.huawei.hms.iap.IapClient
import com.huawei.hms.iap.entity.InAppPurchaseData
import com.huawei.hms.iap.entity.OrderStatusCode
import com.huawei.hms.iap.entity.OwnedPurchasesReq
import com.huawei.hms.iap.entity.PurchaseIntentReq

/** Thin Huawei SDK bridge. Returned references remain untrusted until server verification. */
internal class HuaweiAppGalleryIapBridge(private val activity: Activity) : AppGalleryIapBridge {
    private val client = Iap.getIapClient(activity)

    override fun purchase(
        productId: String,
        developerPayload: String,
        complete: (Result<Unit>) -> Unit,
    ) {
        val request = PurchaseIntentReq().apply {
            this.productId = productId
            priceType = IapClient.PriceType.IN_APP_NONCONSUMABLE
            this.developerPayload = developerPayload
        }
        client.createPurchaseIntent(request)
            .addOnSuccessListener { result ->
                runCatching {
                    val status = result.status ?: error("AppGallery checkout unavailable")
                    require(status.hasResolution())
                    status.startResolutionForResult(activity, PURCHASE_REQUEST_CODE)
                }.fold({ complete(Result.success(Unit)) }, { complete(Result.failure(it)) })
            }
            .addOnFailureListener { complete(Result.failure(it)) }
    }

    override fun parsePurchaseResult(data: Any, developerPayload: String): AppGalleryPurchaseResult {
        val result = client.parsePurchaseResultInfoFromIntent(data as? Intent
            ?: return AppGalleryPurchaseResult.NotCompleted)
        if (result.returnCode == OrderStatusCode.ORDER_PRODUCT_OWNED) {
            return AppGalleryPurchaseResult.AlreadyOwned
        }
        if (result.returnCode != OrderStatusCode.ORDER_STATE_SUCCESS) {
            return AppGalleryPurchaseResult.NotCompleted
        }
        return reference(result.inAppPurchaseData, developerPayload)
            ?.let(AppGalleryPurchaseResult::Completed) ?: AppGalleryPurchaseResult.NotCompleted
    }

    override fun restore(
        developerPayload: String,
        complete: (Result<List<AppGalleryPurchaseReference>>) -> Unit,
    ) {
        val request = OwnedPurchasesReq().apply {
            priceType = IapClient.PriceType.IN_APP_NONCONSUMABLE
        }
        client.obtainOwnedPurchases(request)
            .addOnSuccessListener { result ->
                complete(runCatching {
                    result.inAppPurchaseDataList.orEmpty().mapNotNull { reference(it, developerPayload) }
                })
            }
            .addOnFailureListener { complete(Result.failure(it)) }
    }

    private fun reference(raw: String?, developerPayload: String): AppGalleryPurchaseReference? = runCatching {
        require(!raw.isNullOrBlank() && raw.toByteArray().size <= MAX_PURCHASE_DATA_BYTES)
        val purchase = InAppPurchaseData(raw)
        require(purchase.developerPayload == developerPayload)
        AppGalleryPurchaseReference(purchase.orderID, purchase.purchaseToken, purchase.productId)
    }.getOrNull()

    internal companion object {
        const val PURCHASE_REQUEST_CODE = 0x5343
        private const val MAX_PURCHASE_DATA_BYTES = 16 * 1024
    }
}
