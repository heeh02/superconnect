package com.superconnect.receiver

import java.nio.charset.StandardCharsets
import java.util.Base64

private class FakeBridge : AppGalleryIapBridge {
    var started: ((Result<Unit>) -> Unit)? = null
    var purchaseProduct = ""
    var developerPayload = ""
    var parsed: AppGalleryPurchaseResult = AppGalleryPurchaseResult.NotCompleted
    var restored: Result<List<AppGalleryPurchaseReference>> = Result.success(emptyList())

    override fun purchase(productId: String, developerPayload: String, complete: (Result<Unit>) -> Unit) {
        purchaseProduct = productId
        this.developerPayload = developerPayload
        started = complete
    }

    override fun parsePurchaseResult(data: Any, developerPayload: String): AppGalleryPurchaseResult = parsed
    override fun restore(developerPayload: String, complete: (Result<List<AppGalleryPurchaseReference>>) -> Unit) =
        complete(restored)
}

fun main() {
    val subject = "email_" + "B".repeat(43)
    val session = session(subject)
    val bridge = FakeBridge()
    val effect = HuaweiAppGalleryIapEffect(bridge)
    check(effect.bindAccount(session))

    var purchase: Result<AppGalleryPurchaseReference>? = null
    effect.purchase(SUPPORTER) { purchase = it }
    check(bridge.purchaseProduct == SUPPORTER && bridge.developerPayload == subject)
    bridge.started?.invoke(Result.success(Unit))
    bridge.parsed = AppGalleryPurchaseResult.Completed(
        AppGalleryPurchaseReference("order-1", "token-1", SUPPORTER),
    )
    check(effect.onActivityResult(HuaweiAppGalleryIapBridge.PURCHASE_REQUEST_CODE, Any()))
    check(purchase?.getOrNull()?.purchaseOrderId == "order-1")
    check(!effect.onActivityResult(HuaweiAppGalleryIapBridge.PURCHASE_REQUEST_CODE, Any()))

    var cancelled: Result<AppGalleryPurchaseReference>? = null
    effect.purchase(SUPPORTER) { cancelled = it }
    bridge.started?.invoke(Result.success(Unit))
    bridge.parsed = AppGalleryPurchaseResult.NotCompleted
    check(effect.onActivityResult(HuaweiAppGalleryIapBridge.PURCHASE_REQUEST_CODE, Any()))
    check(cancelled?.isFailure == true)

    bridge.restored = Result.success(listOf(
        AppGalleryPurchaseReference("order-owned", "token-owned", SUPPORTER),
    ))
    var alreadyOwned: Result<AppGalleryPurchaseReference>? = null
    effect.purchase(SUPPORTER) { alreadyOwned = it }
    bridge.started?.invoke(Result.success(Unit))
    bridge.parsed = AppGalleryPurchaseResult.AlreadyOwned
    check(effect.onActivityResult(HuaweiAppGalleryIapBridge.PURCHASE_REQUEST_CODE, Any()))
    check(alreadyOwned?.getOrNull()?.purchaseOrderId == "order-owned")

    bridge.restored = Result.success(listOf(
        AppGalleryPurchaseReference("order-2", "token-2", SUPPORTER),
        AppGalleryPurchaseReference("order-3", "token-3", ALL_DEVICE),
    ))
    var restored: Result<AppGalleryPurchaseReference>? = null
    effect.restore { restored = it }
    check(restored?.getOrNull()?.productId == ALL_DEVICE)

    effect.close()
    println("android_appgallery_iap_effect_ok")
}

private fun session(subject: String): CommercialAccountSession {
    val payload = "{" +
        "\"contract\":\"SC-EMAIL-ACTIVATION-v1\"," +
        "\"subject\":\"$subject\"," +
        "\"issuedAtUnixSeconds\":1000," +
        "\"expiresAtUnixSeconds\":1900," +
        "\"nonceBase64URL\":\"${encode(ByteArray(16) { 1 })}\"}"
    return CommercialAccountSession(
        "emailv1.${encode(payload.toByteArray(StandardCharsets.UTF_8))}.${encode(ByteArray(32) { 2 })}",
        1900,
    )
}

private fun encode(bytes: ByteArray): String = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
private const val SUPPORTER = "com.superconnect.commercial.supporter6.v1"
private const val ALL_DEVICE = "com.superconnect.commercial.all-device66.v1"
