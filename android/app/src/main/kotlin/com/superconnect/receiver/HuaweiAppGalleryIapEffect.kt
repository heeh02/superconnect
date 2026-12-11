package com.superconnect.receiver

import java.util.concurrent.atomic.AtomicBoolean

internal interface AppGalleryIapBridge {
    fun purchase(productId: String, developerPayload: String, complete: (Result<Unit>) -> Unit)
    fun parsePurchaseResult(data: Any, developerPayload: String): AppGalleryPurchaseResult
    fun restore(developerPayload: String, complete: (Result<List<AppGalleryPurchaseReference>>) -> Unit)
}

internal sealed interface AppGalleryPurchaseResult {
    data class Completed(val reference: AppGalleryPurchaseReference) : AppGalleryPurchaseResult
    data object AlreadyOwned : AppGalleryPurchaseResult
    data object NotCompleted : AppGalleryPurchaseResult
}

/** Owns one pending Huawei Activity result and maps it to the existing purchase-effect contract. */
internal class HuaweiAppGalleryIapEffect(
    private val bridge: AppGalleryIapBridge,
) : AppGalleryPurchaseEffect {
    private data class Pending(
        val expectedProductId: String,
        val complete: (Result<AppGalleryPurchaseReference>) -> Unit,
        val settled: AtomicBoolean = AtomicBoolean(false),
    )

    private val lock = Any()
    private var accountBinding: String? = null
    private var pending: Pending? = null

    override fun bindAccount(session: CommercialAccountSession): Boolean {
        val subject = CommercialEmailSessionBinding.applicationUserName(session) ?: return false
        synchronized(lock) { accountBinding = subject }
        return true
    }

    override fun purchase(
        productId: String,
        complete: (Result<AppGalleryPurchaseReference>) -> Unit,
    ) {
        val binding = synchronized(lock) { accountBinding }
            ?: return complete(Result.failure(IllegalStateException("AppGallery account missing")))
        val operation = Pending(productId, complete)
        synchronized(lock) {
            if (pending != null) return complete(Result.failure(IllegalStateException("AppGallery purchase pending")))
            pending = operation
        }
        runCatching {
            bridge.purchase(productId, binding) { started ->
                started.exceptionOrNull()?.let { settle(operation, Result.failure(it)) }
            }
        }.onFailure { settle(operation, Result.failure(it)) }
    }

    override fun restore(complete: (Result<AppGalleryPurchaseReference>) -> Unit) {
        if (synchronized(lock) { accountBinding } == null) {
            complete(Result.failure(IllegalStateException("AppGallery account missing")))
            return
        }
        bridge.restore(synchronized(lock) { accountBinding }!!) { result ->
            complete(result.mapCatching { references ->
                references.filter { it.productId in PRODUCT_IDS }
                    .maxByOrNull { if (it.productId == ALL_DEVICE_PRODUCT_ID) 1 else 0 }
                    ?: error("No owned Superconnect product")
            })
        }
    }

    fun onActivityResult(requestCode: Int, data: Any?): Boolean {
        if (requestCode != HuaweiAppGalleryIapBridge.PURCHASE_REQUEST_CODE) return false
        val operation = synchronized(lock) { pending } ?: return false
        when (val result = data?.let { bridge.parsePurchaseResult(it, synchronized(lock) { accountBinding }!!) }) {
            is AppGalleryPurchaseResult.Completed -> settle(operation,
                if (result.reference.productId == operation.expectedProductId) Result.success(result.reference)
                else Result.failure(IllegalStateException("AppGallery product mismatch")))
            AppGalleryPurchaseResult.AlreadyOwned -> restoreOwned(operation)
            else -> settle(operation, Result.failure(IllegalStateException("AppGallery purchase not completed")))
        }
        return true
    }

    private fun restoreOwned(operation: Pending) {
        val binding = synchronized(lock) { accountBinding }
            ?: return settle(operation, Result.failure(IllegalStateException("AppGallery account missing")))
        bridge.restore(binding) { restored ->
            settle(operation, restored.mapCatching { references ->
                references.firstOrNull { it.productId == operation.expectedProductId }
                    ?: error("Owned AppGallery product not found")
            })
        }
    }

    fun close() {
        val operation = synchronized(lock) {
            accountBinding = null
            pending.also { pending = null }
        }
        operation?.let { settle(it, Result.failure(IllegalStateException("AppGallery effect closed"))) }
    }

    private fun settle(operation: Pending, result: Result<AppGalleryPurchaseReference>) {
        if (!operation.settled.compareAndSet(false, true)) return
        synchronized(lock) { if (pending === operation) pending = null }
        operation.complete(result)
    }

    private companion object {
        const val ALL_DEVICE_PRODUCT_ID = "com.superconnect.commercial.all-device66.v1"
        val PRODUCT_IDS = setOf(
            "com.superconnect.commercial.supporter6.v1",
            ALL_DEVICE_PRODUCT_ID,
        )
    }
}
