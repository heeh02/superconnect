package com.superconnect.receiver

import android.content.SharedPreferences
import java.util.Base64
import java.util.ArrayDeque

internal class MemoryPreferences : SharedPreferences {
    private val values = linkedMapOf<String, Any?>()
    var commitResult = true
    var commitCount = 0
    private val queuedCommitResults = ArrayDeque<Boolean>()

    fun queueCommitResults(vararg results: Boolean) {
        results.forEach(queuedCommitResults::addLast)
    }

    override fun getAll(): Map<String, *> = values.toMap()
    override fun getString(key: String, defValue: String?): String? = values[key] as? String ?: defValue
    @Suppress("UNCHECKED_CAST")
    override fun getStringSet(key: String, defValue: Set<String>?): Set<String>? =
        values[key] as? Set<String> ?: defValue
    override fun getInt(key: String, defValue: Int): Int = values[key] as? Int ?: defValue
    override fun getLong(key: String, defValue: Long): Long = values[key] as? Long ?: defValue
    override fun getFloat(key: String, defValue: Float): Float = values[key] as? Float ?: defValue
    override fun getBoolean(key: String, defValue: Boolean): Boolean = values[key] as? Boolean ?: defValue
    override fun contains(key: String): Boolean = values.containsKey(key)
    override fun edit(): SharedPreferences.Editor = Editor()
    override fun registerOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener) = Unit
    override fun unregisterOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener) = Unit

    private inner class Editor : SharedPreferences.Editor {
        private val changes = linkedMapOf<String, Any?>()
        private val removed = linkedSetOf<String>()
        private var clear = false

        override fun putString(key: String, value: String?): SharedPreferences.Editor = change(key, value)
        override fun putStringSet(key: String, value: Set<String>?): SharedPreferences.Editor = change(key, value)
        override fun putInt(key: String, value: Int): SharedPreferences.Editor = change(key, value)
        override fun putLong(key: String, value: Long): SharedPreferences.Editor = change(key, value)
        override fun putFloat(key: String, value: Float): SharedPreferences.Editor = change(key, value)
        override fun putBoolean(key: String, value: Boolean): SharedPreferences.Editor = change(key, value)
        override fun remove(key: String): SharedPreferences.Editor { removed += key; return this }
        override fun clear(): SharedPreferences.Editor { clear = true; return this }
        override fun commit(): Boolean {
            commitCount += 1
            val result = if (queuedCommitResults.isEmpty()) commitResult
                else queuedCommitResults.removeFirst()
            if (!result) return false
            if (clear) values.clear()
            removed.forEach(values::remove)
            changes.forEach { (key, value) -> if (value == null) values.remove(key) else values[key] = value }
            return true
        }
        override fun apply() { commit() }
        private fun change(key: String, value: Any?): SharedPreferences.Editor {
            changes[key] = value; removed.remove(key); return this
        }
    }
}

internal fun store(prefs: SharedPreferences) = CommercialGrantStore(
    prefs,
    { Base64.getEncoder().encodeToString(it) },
    { Base64.getDecoder().decode(it) },
)

fun main() {
    val prefs = MemoryPreferences()
    val grant = CommercialSignedGrant(byteArrayOf(1, 2, 3), 2_000_000_001)
    val initial = store(prefs)
    check(initial.save(grant))
    check(initial.load()?.token?.contentEquals(grant.token) == true)

    check(initial.markAccountDeleted().complete)
    check(prefs.commitCount == 3)
    check(initial.load() == null)
    check(store(prefs).load() == null) // restart must not revive the stale grant

    val renewed = CommercialSignedGrant(byteArrayOf(4, 5, 6), 2_000_000_002)
    check(initial.save(renewed)) // a fresh accepted grant clears the deletion fence atomically
    check(store(prefs).load()?.token?.contentEquals(renewed.token) == true)

    val revokedPrefs = MemoryPreferences()
    val revokedStore = store(revokedPrefs)
    check(revokedStore.save(grant))
    check(revokedStore.markAccessRevoked().complete)
    check(revokedStore.load() == null)
    check(store(revokedPrefs).load() == null) // sign-out/refund fence survives restart
    check(revokedStore.save(renewed)) // only a newly verified grant clears the revocation fence
    check(store(revokedPrefs).load()?.token?.contentEquals(renewed.token) == true)

    val cleanupFailurePrefs = MemoryPreferences()
    val cleanupFailureStore = store(cleanupFailurePrefs)
    check(cleanupFailureStore.save(grant))
    cleanupFailurePrefs.queueCommitResults(true, false)
    val cleanupFailure = cleanupFailureStore.markAccessRevoked()
    check(cleanupFailure.durable && !cleanupFailure.cacheCleared && !cleanupFailure.complete)
    check(cleanupFailurePrefs.contains("signedGrant")) // stale ciphertext remains after delete failure
    check(cleanupFailureStore.load() == null)
    check(store(cleanupFailurePrefs).load() == null) // restart still cannot resurrect it
    check(cleanupFailureStore.save(renewed))
    check(store(cleanupFailurePrefs).load()?.token?.contentEquals(renewed.token) == true)

    val fenceFailurePrefs = MemoryPreferences()
    val fenceFailureStore = store(fenceFailurePrefs)
    check(fenceFailureStore.save(grant))
    fenceFailurePrefs.queueCommitResults(false)
    val fenceFailure = fenceFailureStore.markAccessRevoked()
    check(!fenceFailure.durable && !fenceFailure.complete)
    check(store(fenceFailurePrefs).load()?.token?.contentEquals(grant.token) == true)
    println("android commercial deletion/revocation fence restart contracts ok")
}
