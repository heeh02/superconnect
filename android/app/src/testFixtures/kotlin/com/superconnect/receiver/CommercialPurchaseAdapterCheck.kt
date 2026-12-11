package com.superconnect.receiver

private val TEST_SESSION = CommercialAccountSession("test-session", 2_000_000_000)

private class GalleryEffect : AppGalleryPurchaseEffect {
    override fun purchase(productId: String, complete: (Result<AppGalleryPurchaseReference>) -> Unit) =
        complete(Result.success(AppGalleryPurchaseReference("order-1", "token-1", productId)))

    override fun restore(complete: (Result<AppGalleryPurchaseReference>) -> Unit) =
        complete(Result.success(AppGalleryPurchaseReference(
            "order-restore", "token-restore", "com.superconnect.commercial.supporter6.v1",
        )))
}

private class DirectEffect : ApprovedDirectCheckoutEffect {
    override fun start(productId: String, complete: (Result<String>) -> Unit) =
        complete(Result.success("checkout-1"))

    override fun restore(complete: (Result<String>) -> Unit) = complete(Result.success("checkout-restore"))
}

private class CallbackRaceGalleryEffect : AppGalleryPurchaseEffect {
    override fun purchase(productId: String, complete: (Result<AppGalleryPurchaseReference>) -> Unit) {
        complete(Result.success(AppGalleryPurchaseReference("order-race", "token-race", productId)))
        complete(Result.failure(IllegalStateException("duplicate callback")))
        error("provider callback returned after completion")
    }

    override fun restore(complete: (Result<AppGalleryPurchaseReference>) -> Unit) {
        complete(Result.success(AppGalleryPurchaseReference(
            "order-race-restore", "token-race-restore", "com.superconnect.commercial.supporter6.v1",
        )))
        error("provider restore returned after completion")
    }
}

private class CallbackRaceDirectEffect : ApprovedDirectCheckoutEffect {
    override fun start(productId: String, complete: (Result<String>) -> Unit) {
        complete(Result.success("checkout-race"))
        complete(Result.failure(IllegalStateException("duplicate callback")))
        error("provider callback returned after completion")
    }

    override fun restore(complete: (Result<String>) -> Unit) {
        complete(Result.success("checkout-race-restore"))
        error("provider restore returned after completion")
    }
}

private fun providerCallbacksCompleteExactlyOnce() {
    val gallery = AppGalleryPurchaseAdapter(CallbackRaceGalleryEffect())
    var galleryPurchaseCompletions = 0
    gallery.purchase("com.superconnect.commercial.supporter6.v1", TEST_SESSION) { galleryPurchaseCompletions += 1 }
    check(galleryPurchaseCompletions == 1) {
        "AppGallery purchase adapter delivered duplicate completion"
    }
    var galleryRestoreCompletions = 0
    gallery.restore(TEST_SESSION) { galleryRestoreCompletions += 1 }
    check(galleryRestoreCompletions == 1) {
        "AppGallery restore adapter delivered duplicate completion"
    }

    val direct = ApprovedDirectCheckoutAdapter(CallbackRaceDirectEffect())
    var directPurchaseCompletions = 0
    direct.purchase("com.superconnect.commercial.all-device66.v1", TEST_SESSION) { directPurchaseCompletions += 1 }
    check(directPurchaseCompletions == 1) {
        "direct checkout purchase adapter delivered duplicate completion"
    }
    var directRestoreCompletions = 0
    direct.restore(TEST_SESSION) { directRestoreCompletions += 1 }
    check(directRestoreCompletions == 1) {
        "direct checkout restore adapter delivered duplicate completion"
    }
}

private fun purchaseChannelNeverFallsBackAcrossDistributionModes() {
    val store = AppGalleryPurchaseAdapter(GalleryEffect())
    val direct = ApprovedDirectCheckoutAdapter(DirectEffect())
    check(commercialPurchaseAdapterFor(
        CommercialPurchaseChannel.AppGalleryStore, store, direct,
    ) === store) {
        "AppGallery Store channel did not select the Store adapter"
    }
    check(commercialPurchaseAdapterFor(
        CommercialPurchaseChannel.ApprovedDirectApk, store, direct,
    ) === direct) {
        "approved direct APK channel did not select the direct adapter"
    }
    check(commercialPurchaseAdapterFor(
        CommercialPurchaseChannel.AppGalleryStore, null, direct,
    ) == null) {
        "AppGallery Store channel fell back to the direct checkout adapter"
    }
}

fun main() {
    providerCallbacksCompleteExactlyOnce()
    purchaseChannelNeverFallsBackAcrossDistributionModes()
    val gallery = AppGalleryPurchaseAdapter(GalleryEffect())
    var reference: CommercialProviderReference? = null
    gallery.purchase("com.superconnect.commercial.supporter6.v1", TEST_SESSION) { result -> reference = result.getOrNull() }
    check(reference == CommercialProviderReference.AppGallery(
        "order-1", "token-1", "com.superconnect.commercial.supporter6.v1",
    ))
    var rejected = false
    gallery.purchase("attacker-product", TEST_SESSION) { rejected = it.isFailure }
    check(rejected)

    val direct = ApprovedDirectCheckoutAdapter(DirectEffect())
    reference = null
    direct.purchase("com.superconnect.commercial.all-device66.v1", TEST_SESSION) { result -> reference = result.getOrNull() }
    check(reference == CommercialProviderReference.ApprovedDirectCheckout("checkout-1"))
    println("android commercial purchase adapters return only server references")
}
