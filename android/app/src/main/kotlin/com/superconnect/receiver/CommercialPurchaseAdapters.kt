package com.superconnect.receiver

import java.util.concurrent.atomic.AtomicBoolean

/** Provider SDKs are replaceable effects and return only minimal server references. */
internal interface CommercialPurchaseAdapter {
    val effectBusy: Boolean
    fun purchase(
        productId: String,
        session: CommercialAccountSession,
        complete: (Result<CommercialProviderReference>) -> Unit,
    )
    fun restore(
        session: CommercialAccountSession,
        complete: (Result<CommercialProviderReference>) -> Unit,
    )
    fun fenceAccountDeletion(): Boolean
}

/** Optional callback seam used only by the approved direct-distribution adapter. */
internal interface DirectCheckoutCallbackConsumer {
    fun consumeCheckoutCallback(callback: String?): Boolean
}

/** Durable, account-free handoff for a callback received after the browser killed the process. */
internal interface DirectCheckoutReferenceStore {
    fun beginCheckout(): Boolean
    fun fenceAccountDeletion(): Boolean
    fun save(reference: CommercialProviderReference.ApprovedDirectCheckout): Boolean
    fun take(): CommercialProviderReference.ApprovedDirectCheckout?
}

/** Direct adapters expose a pending reference only to the composition-root account owner. */
internal interface DirectCheckoutReferenceHolder {
    fun takeStoredCheckoutReference(): CommercialProviderReference.ApprovedDirectCheckout?
}

/** The distribution channel is part of the composition root, never an implicit adapter fallback. */
internal enum class CommercialPurchaseChannel {
    AppGalleryStore,
    ApprovedDirectApk;

    companion object {
        const val METADATA_NAME = "com.superconnect.purchase_channel"

        fun fromWireValue(value: String?): CommercialPurchaseChannel = when (value) {
            "approved-direct-apk" -> ApprovedDirectApk
            else -> AppGalleryStore
        }
    }
}

internal fun commercialPurchaseAdapterFor(
    channel: CommercialPurchaseChannel,
    storeAdapter: CommercialPurchaseAdapter?,
    directCheckoutAdapter: CommercialPurchaseAdapter?,
): CommercialPurchaseAdapter? = when (channel) {
    CommercialPurchaseChannel.AppGalleryStore -> storeAdapter
    CommercialPurchaseChannel.ApprovedDirectApk -> directCheckoutAdapter
}

internal interface AppGalleryPurchaseEffect {
    fun bindAccount(session: CommercialAccountSession): Boolean = true
    fun purchase(productId: String, complete: (Result<AppGalleryPurchaseReference>) -> Unit)
    fun restore(complete: (Result<AppGalleryPurchaseReference>) -> Unit)
}

internal data class AppGalleryPurchaseReference(
    val purchaseOrderId: String,
    val purchaseToken: String,
    val productId: String,
) {
    init {
        require(commercialValidOpaque(purchaseOrderId, 256))
        require(commercialValidOpaque(purchaseToken, 256))
        require(commercialValidOpaque(productId))
    }
}

/** AppGallery callback is not authority; it is converted to a minimal server reference only. */
internal class AppGalleryPurchaseAdapter(
    private val effect: AppGalleryPurchaseEffect,
) : CommercialPurchaseAdapter {
    private val effectLock = Any()
    private var pendingEffect = false
    private var deletionFenced = false

    override val effectBusy: Boolean get() = synchronized(effectLock) { pendingEffect }

    override fun purchase(
        productId: String,
        session: CommercialAccountSession,
        complete: (Result<CommercialProviderReference>) -> Unit,
    ) {
        if (productId !in PRODUCT_IDS) {
            complete(Result.failure(IllegalArgumentException("unsupported AppGallery product")))
            return
        }
        if (!beginEffect()) {
            complete(Result.failure(IllegalStateException("AppGallery effect already pending")))
            return
        }
        val deliver = effectCompletion(complete)
        runCatching {
            if (!effect.bindAccount(session)) {
                error("invalid AppGallery account binding")
            }
            effect.purchase(productId) { result ->
                deliver(result.map { reference ->
                    require(reference.productId == productId)
                    CommercialProviderReference.AppGallery(
                        reference.purchaseOrderId, reference.purchaseToken, reference.productId,
                    )
                })
            }
        }.onFailure { deliver(Result.failure(it)) }
    }

    override fun restore(
        session: CommercialAccountSession,
        complete: (Result<CommercialProviderReference>) -> Unit,
    ) {
        if (!beginEffect()) {
            complete(Result.failure(IllegalStateException("AppGallery effect already pending")))
            return
        }
        val deliver = effectCompletion(complete)
        runCatching {
            if (!effect.bindAccount(session)) {
                error("invalid AppGallery account binding")
            }
            effect.restore { result ->
                deliver(result.map { reference ->
                    require(reference.productId in PRODUCT_IDS)
                    CommercialProviderReference.AppGallery(
                        reference.purchaseOrderId, reference.purchaseToken, reference.productId,
                    )
                })
            }
        }.onFailure { deliver(Result.failure(it)) }
    }

    override fun fenceAccountDeletion(): Boolean = synchronized(effectLock) {
        if (pendingEffect) false else {
            deletionFenced = true
            true
        }
    }

    private fun beginEffect(): Boolean = synchronized(effectLock) {
        if (pendingEffect) false else {
            deletionFenced = false
            pendingEffect = true
            true
        }
    }

    private fun effectCompletion(
        complete: (Result<CommercialProviderReference>) -> Unit,
    ): (Result<CommercialProviderReference>) -> Unit {
        val once = AtomicBoolean(false)
        return callback@{ result ->
            if (!once.compareAndSet(false, true)) return@callback
            try {
                if (synchronized(effectLock) { !deletionFenced }) complete(result)
            } finally {
                synchronized(effectLock) { pendingEffect = false }
            }
        }
    }

    private companion object {
        val PRODUCT_IDS = setOf(
            "com.superconnect.commercial.supporter6.v1",
            "com.superconnect.commercial.all-device66.v1",
        )
    }
}

internal interface ApprovedDirectCheckoutEffect {
    val effectBusy: Boolean get() = false
    fun start(productId: String, complete: (Result<String>) -> Unit)
    fun restore(complete: (Result<String>) -> Unit)
    fun fenceAccountDeletion(): Boolean = !effectBusy
}

/** Direct checkout may be offered only when approved; browser return data is still just a reference. */
internal class ApprovedDirectCheckoutAdapter(
    private val effect: ApprovedDirectCheckoutEffect,
) : CommercialPurchaseAdapter, DirectCheckoutCallbackConsumer, DirectCheckoutReferenceHolder {
    override val effectBusy: Boolean get() = effect.effectBusy

    override fun purchase(
        productId: String,
        session: CommercialAccountSession,
        complete: (Result<CommercialProviderReference>) -> Unit,
    ) {
        val deliver = exactlyOnce(complete)
        if (productId !in PRODUCT_IDS) {
            deliver(Result.failure(IllegalArgumentException("unsupported direct product")))
            return
        }
        runCatching {
            effect.start(productId) { result ->
                deliver(result.map { CommercialProviderReference.ApprovedDirectCheckout(it) })
            }
        }.onFailure { deliver(Result.failure(it)) }
    }

    override fun restore(
        session: CommercialAccountSession,
        complete: (Result<CommercialProviderReference>) -> Unit,
    ) {
        val deliver = exactlyOnce(complete)
        runCatching {
            effect.restore { result ->
                deliver(result.map { CommercialProviderReference.ApprovedDirectCheckout(it) })
            }
        }.onFailure { deliver(Result.failure(it)) }
    }

    override fun consumeCheckoutCallback(callback: String?): Boolean =
        (effect as? DirectCheckoutCallbackConsumer)?.consumeCheckoutCallback(callback) == true

    override fun takeStoredCheckoutReference(): CommercialProviderReference.ApprovedDirectCheckout? =
        (effect as? DirectCheckoutReferenceHolder)?.takeStoredCheckoutReference()

    override fun fenceAccountDeletion(): Boolean = effect.fenceAccountDeletion()

    private companion object {
        val PRODUCT_IDS = setOf(
            "com.superconnect.commercial.supporter6.v1",
            "com.superconnect.commercial.all-device66.v1",
        )
    }
}

private fun <T> exactlyOnce(complete: (Result<T>) -> Unit): (Result<T>) -> Unit {
    val delivered = AtomicBoolean(false)
    return { result -> if (delivered.compareAndSet(false, true)) complete(result) }
}
