package com.superconnect.receiver

private const val BARRIER_TRANSACTION_ID = "txn_01h04vsbhqc62t8hmd4z3b578c"
private val TEST_SESSION = CommercialAccountSession("test-session", 2_000_000_000)

private class FencedReferenceStore : DirectCheckoutReferenceStore {
    private var reference: CommercialProviderReference.ApprovedDirectCheckout? = null
    private var fenced = false

    override fun beginCheckout(): Boolean { reference = null; fenced = false; return true }
    override fun fenceAccountDeletion(): Boolean { reference = null; fenced = true; return true }
    override fun save(reference: CommercialProviderReference.ApprovedDirectCheckout): Boolean {
        if (fenced) return false
        this.reference = reference
        return true
    }
    override fun take(): CommercialProviderReference.ApprovedDirectCheckout? {
        if (fenced) return null
        return reference.also { reference = null }
    }
}

private class DelayedGalleryEffect : AppGalleryPurchaseEffect {
    var purchaseCompletion: ((Result<AppGalleryPurchaseReference>) -> Unit)? = null
    override fun purchase(
        productId: String,
        complete: (Result<AppGalleryPurchaseReference>) -> Unit,
    ) { purchaseCompletion = complete }
    override fun restore(complete: (Result<AppGalleryPurchaseReference>) -> Unit) = Unit
}

fun main() {
    val galleryEffect = DelayedGalleryEffect()
    val gallery = AppGalleryPurchaseAdapter(galleryEffect)
    gallery.purchase("com.superconnect.commercial.supporter6.v1", TEST_SESSION) {}
    check(gallery.effectBusy)
    check(!gallery.fenceAccountDeletion())
    checkNotNull(galleryEffect.purchaseCompletion).invoke(Result.success(
        AppGalleryPurchaseReference(
            "order-delayed",
            "token-delayed",
            "com.superconnect.commercial.supporter6.v1",
        ),
    ))
    check(!gallery.effectBusy)
    check(gallery.fenceAccountDeletion())

    val store = FencedReferenceStore()
    val effect = AndroidApprovedDirectCheckoutEffect(
        "https://license.example/checkout",
        store,
    ) {}
    val direct = ApprovedDirectCheckoutAdapter(effect)
    var completedReference: CommercialProviderReference? = null
    direct.purchase("com.superconnect.commercial.supporter6.v1", TEST_SESSION) {
        completedReference = it.getOrNull()
    }
    check(direct.effectBusy)
    check(!direct.fenceAccountDeletion())
    check(direct.consumeCheckoutCallback(
        "superconnect://checkout?transactionId=$BARRIER_TRANSACTION_ID",
    ))
    check(completedReference == CommercialProviderReference.ApprovedDirectCheckout(BARRIER_TRANSACTION_ID))
    check(!direct.effectBusy)

    // The deletion operation is now in flight. A delayed 204 keeps this fence active while late
    // warm and cold browser returns are rejected and cannot recreate a pending reference.
    check(direct.fenceAccountDeletion())
    check(!direct.consumeCheckoutCallback(
        "superconnect://checkout?transactionId=$BARRIER_TRANSACTION_ID",
    ))
    check(direct.takeStoredCheckoutReference() == null)
    val restarted = ApprovedDirectCheckoutAdapter(AndroidApprovedDirectCheckoutEffect(
        "https://license.example/checkout",
        store,
    ) {})
    check(!restarted.consumeCheckoutCallback(
        "superconnect://checkout?transactionId=$BARRIER_TRANSACTION_ID",
    ))
    check(restarted.takeStoredCheckoutReference() == null)

    // Only a new explicit checkout start clears the deletion fence.
    restarted.purchase("com.superconnect.commercial.all-device66.v1", TEST_SESSION) {}
    check(restarted.consumeCheckoutCallback(
        "superconnect://checkout?transactionId=$BARRIER_TRANSACTION_ID",
    ))
    println("android purchase/delete delayed callback barrier ok")
}
