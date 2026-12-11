package com.superconnect.receiver

import android.content.Context

/**
 * Stores one opaque callback reference so a browser return survives an Android process death.
 * Account, price, product and grant facts never enter this cache.
 */
internal class AndroidDirectCheckoutReferenceStore(context: Context) : DirectCheckoutReferenceStore {
    private val preferences = context.applicationContext.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)

    override fun beginCheckout(): Boolean = synchronized(LOCK) {
        runCatching {
            preferences.edit().remove(REFERENCE_KEY).remove(DELETION_FENCE_KEY).commit()
        }.getOrDefault(false)
    }

    override fun fenceAccountDeletion(): Boolean = synchronized(LOCK) {
        runCatching {
            preferences.edit().remove(REFERENCE_KEY).putBoolean(DELETION_FENCE_KEY, true).commit()
        }.getOrDefault(false)
    }

    override fun save(reference: CommercialProviderReference.ApprovedDirectCheckout): Boolean =
        synchronized(LOCK) {
            if (runCatching { preferences.getBoolean(DELETION_FENCE_KEY, false) }.getOrDefault(true)) {
                return@synchronized false
            }
            runCatching {
                preferences.edit()
                    .putString(REFERENCE_KEY, reference.checkoutSessionId)
                    .commit()
            }.getOrDefault(false)
        }

    override fun take(): CommercialProviderReference.ApprovedDirectCheckout? = synchronized(LOCK) {
        if (runCatching { preferences.getBoolean(DELETION_FENCE_KEY, false) }.getOrDefault(true)) {
            runCatching { preferences.edit().remove(REFERENCE_KEY).commit() }
            return@synchronized null
        }
        val value = runCatching { preferences.getString(REFERENCE_KEY, null) }.getOrNull()
            ?: return@synchronized null
        val reference = value.takeIf(CommercialCheckoutCallback::isValidTransactionId)?.let {
            CommercialProviderReference.ApprovedDirectCheckout(it)
        }
        if (reference == null) {
            runCatching { preferences.edit().remove(REFERENCE_KEY).commit() }
            return@synchronized null
        }
        if (runCatching { preferences.edit().remove(REFERENCE_KEY).commit() }.getOrDefault(false)) {
            reference
        } else {
            null
        }
    }

    private companion object {
        val LOCK = Any()
        const val PREFERENCES = "sc_direct_checkout_reference_v1"
        const val REFERENCE_KEY = "transaction_id"
        const val DELETION_FENCE_KEY = "account_deleted"
    }
}
