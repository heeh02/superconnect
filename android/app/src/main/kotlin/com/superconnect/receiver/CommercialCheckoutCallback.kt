package com.superconnect.receiver

import java.net.URI
import java.net.URLDecoder
import java.nio.charset.StandardCharsets

/**
 * The only browser return understood by the direct APK. A browser callback is an opaque provider
 * reference, never an account, product, price or authorization fact.
 */
internal object CommercialCheckoutCallback {
    const val SCHEME = "superconnect"
    const val HOST = "checkout"
    const val TRANSACTION_PARAMETER = "transactionId"

    private const val MAX_CALLBACK_BYTES = 2_048
    private const val MAX_TRANSACTION_ID_BYTES = 64

    /** Returns only a bounded Paddle transaction ID from the exact callback shape. */
    fun parseTransactionId(callback: String?): String? {
        if (callback == null || callback.length > MAX_CALLBACK_BYTES ||
            callback.toByteArray(StandardCharsets.UTF_8).size > MAX_CALLBACK_BYTES) {
            return null
        }
        val uri = runCatching { URI(callback) }.getOrNull() ?: return null
        if (uri.scheme != SCHEME || uri.rawAuthority != HOST ||
            uri.rawPath?.isNotEmpty() == true || uri.rawFragment != null) {
            return null
        }
        val query = uri.rawQuery ?: return null
        if (query.indexOf('&') >= 0) {
            return null
        }
        val equals = query.indexOf('=')
        if (equals <= 0 || equals != query.lastIndexOf('=')) return null
        if (query.substring(0, equals) != TRANSACTION_PARAMETER) return null
        val encodedTransactionId = query.substring(equals + 1)
        if (encodedTransactionId.indexOf('+') >= 0) return null
        val transactionId = runCatching {
            URLDecoder.decode(encodedTransactionId, StandardCharsets.UTF_8.name())
        }.getOrNull() ?: return null
        if (!isValidTransactionId(transactionId)) return null
        return transactionId
    }

    internal fun isValidTransactionId(value: String): Boolean =
        value.toByteArray(StandardCharsets.UTF_8).size <= MAX_TRANSACTION_ID_BYTES &&
            value.startsWith("txn_") && value.length > "txn_".length &&
            value.all { it in TRANSACTION_ID_CHARS }

    fun parseReference(callback: String?): CommercialProviderReference? =
        parseTransactionId(callback)?.let(CommercialProviderReference::ApprovedDirectCheckout)

    private val TRANSACTION_ID_CHARS = ('a'..'z').toSet() + ('A'..'Z').toSet() +
        ('0'..'9').toSet() + setOf('_', '-')
}
