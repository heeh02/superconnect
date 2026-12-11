package com.superconnect.receiver

import java.net.URI
import java.nio.charset.StandardCharsets

/**
 * Android's direct-distribution browser effect. Opening the page is the only native side effect;
 * completion arrives later through the exact app-link callback and is still only a provider
 * reference until the existing account/session and license service verify it.
 */
internal class AndroidApprovedDirectCheckoutEffect(
    private val checkoutUrl: String,
    private val referenceStore: DirectCheckoutReferenceStore,
    private val launchCheckout: (String) -> Unit,
) : ApprovedDirectCheckoutEffect, DirectCheckoutCallbackConsumer, DirectCheckoutReferenceHolder,
    AutoCloseable {
    init { require(validCheckoutUrl(checkoutUrl)) }

    private val lock = Any()
    private var pending: ((Result<String>) -> Unit)? = null
    private var delivering = false

    override val effectBusy: Boolean get() = synchronized(lock) { pending != null || delivering }

    override fun start(productId: String, complete: (Result<String>) -> Unit) {
        if (productId !in PRODUCT_IDS) {
            complete(Result.failure(IllegalArgumentException("unsupported direct product")))
            return
        }
        val accepted = synchronized(lock) {
            if (pending != null || delivering || !referenceStore.beginCheckout()) false else {
                pending = complete
                true
            }
        }
        if (!accepted) {
            complete(Result.failure(IllegalStateException("direct checkout already pending")))
            return
        }
        runCatching { launchCheckout(checkoutUrl) }.onFailure { error ->
            completePending(Result.failure(error))
        }
    }

    /** Direct restore never opens a second payment. Account-session restore uses the server ledger. */
    override fun restore(complete: (Result<String>) -> Unit) =
        complete(Result.failure(IllegalStateException("direct restore uses account session")))

    override fun consumeCheckoutCallback(callback: String?): Boolean {
        val transactionId = CommercialCheckoutCallback.parseTransactionId(callback) ?: return false
        val completion = claimPending()
        if (completion != null) {
            try { completion(Result.success(transactionId)) }
            finally { synchronized(lock) { delivering = false } }
            return true
        }
        val reference = CommercialProviderReference.ApprovedDirectCheckout(transactionId)
        return referenceStore.save(reference)
    }

    override fun takeStoredCheckoutReference(): CommercialProviderReference.ApprovedDirectCheckout? =
        synchronized(lock) { referenceStore.take() }

    override fun fenceAccountDeletion(): Boolean = synchronized(lock) {
        pending == null && !delivering && referenceStore.fenceAccountDeletion()
    }

    override fun close() {
        completePending(Result.failure(IllegalStateException("direct checkout closed")))
    }

    private fun claimPending(): ((Result<String>) -> Unit)? = synchronized(lock) {
        pending?.also {
            pending = null
            delivering = true
        }
    }

    private fun completePending(result: Result<String>) {
        val completion = claimPending() ?: return
        try { completion(result) }
        finally { synchronized(lock) { delivering = false } }
    }

    private companion object {
        val PRODUCT_IDS = setOf(
            "com.superconnect.commercial.supporter6.v1",
            "com.superconnect.commercial.all-device66.v1",
        )

        fun validCheckoutUrl(value: String): Boolean {
            if (value.length > 2_048 || value.toByteArray(StandardCharsets.UTF_8).size > 2_048) return false
            val uri = runCatching { URI(value) }.getOrNull() ?: return false
            return uri.scheme == "https" && uri.rawAuthority?.isNotEmpty() == true &&
                uri.userInfo == null && uri.port == -1 && uri.rawPath == "/checkout" &&
                uri.rawQuery == null && uri.rawFragment == null
        }
    }
}
