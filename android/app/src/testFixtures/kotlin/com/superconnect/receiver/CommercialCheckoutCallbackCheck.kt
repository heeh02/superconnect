package com.superconnect.receiver

private const val TRANSACTION_ID = "txn_01h04vsbhqc62t8hmd4z3b578c"

private class MemoryDirectCheckoutReferenceStore : DirectCheckoutReferenceStore {
    private var value: CommercialProviderReference.ApprovedDirectCheckout? = null
    private var fenced = false

    override fun beginCheckout(): Boolean { value = null; fenced = false; return true }
    override fun fenceAccountDeletion(): Boolean { value = null; fenced = true; return true }

    override fun save(reference: CommercialProviderReference.ApprovedDirectCheckout): Boolean {
        if (fenced) return false
        value = reference
        return true
    }

    override fun take(): CommercialProviderReference.ApprovedDirectCheckout? =
        if (fenced) null else value.also { value = null }
}

fun main() {
    check(CommercialPurchaseChannel.fromWireValue("approved-direct-apk") ==
        CommercialPurchaseChannel.ApprovedDirectApk)
    check(CommercialPurchaseChannel.fromWireValue("appgallery-store") ==
        CommercialPurchaseChannel.AppGalleryStore)
    check(CommercialCheckoutCallback.parseTransactionId(
        "superconnect://checkout?transactionId=$TRANSACTION_ID",
    ) == TRANSACTION_ID)
    check(CommercialCheckoutCallback.parseTransactionId(
        "superconnect://checkout?transactionId=$TRANSACTION_ID&price=600",
    ) == null)
    check(CommercialCheckoutCallback.parseTransactionId(
        "superconnect://wrong?transactionId=$TRANSACTION_ID",
    ) == null)
    check(CommercialCheckoutCallback.parseTransactionId(
        "superconnect://checkout?transactionId=checkout-1",
    ) == null)

    var launched: String? = null
    var reference: CommercialProviderReference? = null
    val store = MemoryDirectCheckoutReferenceStore()
    val effect = AndroidApprovedDirectCheckoutEffect(
        checkoutUrl = "https://license.example/checkout",
        referenceStore = store,
        launchCheckout = { launched = it },
    )
    val adapter = ApprovedDirectCheckoutAdapter(effect)
    adapter.purchase(
        "com.superconnect.commercial.supporter6.v1",
        CommercialAccountSession("test-session", 2_000_000_000),
    ) { result ->
        reference = result.getOrNull()
    }
    check(launched == "https://license.example/checkout")
    check(adapter.consumeCheckoutCallback(
        "superconnect://checkout?transactionId=$TRANSACTION_ID",
    ))
    check(reference == CommercialProviderReference.ApprovedDirectCheckout(TRANSACTION_ID))
    // A cold-start callback has no in-memory purchase operation; retain only the typed opaque
    // transaction reference until the user establishes a fresh account session.
    check(adapter.consumeCheckoutCallback(
        "superconnect://checkout?transactionId=$TRANSACTION_ID",
    ))
    check(store.take()?.checkoutSessionId == TRANSACTION_ID)
    effect.close()
    println("android direct checkout callback parser/effect ok")
}
