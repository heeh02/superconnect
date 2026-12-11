package com.superconnect.receiver

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal data class CommercialGrantFenceResult(
    val durable: Boolean,
    val cacheCleared: Boolean,
) {
    val complete: Boolean get() = durable && cacheCleared
}

/** Encrypted cache for the signed grant; email/session/payment facts are never persisted here. */
internal class CommercialGrantStore internal constructor(
    private val prefs: SharedPreferences,
    private val seal: (ByteArray) -> String?,
    private val open: (String) -> ByteArray?,
) {
    constructor(context: Context) : this(
        context, LEGACY_PREFERENCES_NAME, LEGACY_KEY_ALIAS,
    )

    constructor(context: Context, preferencesName: String, keyAlias: String) : this(
        context.applicationContext.getSharedPreferences(preferencesName, Context.MODE_PRIVATE),
        { sealWithAndroidKeyStore(it, keyAlias) },
        { openWithAndroidKeyStore(it, keyAlias) },
    )

    fun save(grant: CommercialSignedGrant): Boolean = synchronized(LOCK) {
        val material = ByteArray(Long.SIZE_BYTES + grant.token.size)
        ByteBuffer.wrap(material).order(ByteOrder.BIG_ENDIAN)
            .putLong(grant.serverTimeUnixSeconds).put(grant.token)
        val encoded = try { seal(material) } catch (_: Exception) { null }
        material.fill(0)
        if (encoded.isNullOrBlank()) return@synchronized false
        try {
            prefs.edit().putString(KEY, encoded)
                .remove(ACCESS_REVOKED_KEY)
                .remove(DELETED_KEY)
                .commit()
        } catch (_: Exception) { false }
    }

    fun load(): CommercialSignedGrant? = synchronized(LOCK) {
        val fenced = try {
            prefs.getBoolean(ACCESS_REVOKED_KEY, false) || prefs.getBoolean(DELETED_KEY, false)
        } catch (_: Exception) { return@synchronized null }
        if (fenced) return@synchronized null
        val encoded = try { prefs.getString(KEY, null) } catch (_: Exception) { null } ?: return@synchronized null
        val material = try { open(encoded) } catch (_: Exception) { null } ?: return@synchronized null
        try {
            if (material.size !in (Long.SIZE_BYTES + 1)..(Long.SIZE_BYTES + 4_096)) return@synchronized null
            val value = ByteBuffer.wrap(material).order(ByteOrder.BIG_ENDIAN)
            val serverTime = value.long
            val token = ByteArray(value.remaining()).also(value::get)
            try {
                CommercialSignedGrant(token.copyOf(), serverTime)
            } finally {
                token.fill(0)
            }
        } catch (_: Exception) {
            null
        } finally {
            material.fill(0)
        }
    }

    fun clear() = synchronized(LOCK) {
        try { prefs.edit().remove(KEY).commit() } catch (_: Exception) { false }
    }

    /**
     * Persist the fence before attempting cache deletion. A deletion failure may leave encrypted
     * bytes behind, but a restarted process still cannot restore them. Only [save] after a newly
     * verified grant clears this fence.
     */
    fun markAccessRevoked(): CommercialGrantFenceResult = markFence(ACCESS_REVOKED_KEY)

    /** Account deletion remains a distinct terminal fence and is never inferred from revocation. */
    fun markAccountDeleted(): CommercialGrantFenceResult = markFence(DELETED_KEY)

    private fun markFence(key: String): CommercialGrantFenceResult = synchronized(LOCK) {
        val durable = try {
            prefs.edit().putBoolean(key, true).commit() && prefs.getBoolean(key, false)
        } catch (_: Exception) { false }
        if (!durable) return@synchronized CommercialGrantFenceResult(false, false)
        val cleared = try {
            prefs.edit().remove(KEY).commit() && !prefs.contains(KEY)
        } catch (_: Exception) { false }
        CommercialGrantFenceResult(true, cleared)
    }

    companion object {
        internal const val LEGACY_PREFERENCES_NAME = "sc_commercial_grant_v1"
        internal const val DIRECT_V2_PREFERENCES_NAME = "sc_commercial_runtime_grant_v2"
        internal const val LEGACY_KEY_ALIAS = "sc_commercial_grant_cache_key_v1"
        internal const val DIRECT_V2_KEY_ALIAS = "sc_commercial_runtime_grant_cache_key_v2"

        fun directRuntimeV2(context: Context): CommercialGrantStore =
            CommercialGrantStore(context, DIRECT_V2_PREFERENCES_NAME, DIRECT_V2_KEY_ALIAS)

        private val LOCK = Any()
        private const val KEY = "signedGrant"
        private const val ACCESS_REVOKED_KEY = "accessRevoked"
        private const val DELETED_KEY = "accountDeleted"
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val TRANSFORM = "AES/GCM/NoPadding"
        private const val IV_SIZE = 12
        private const val TAG_BITS = 128

        private fun key(alias: String): SecretKey? = try {
            val store = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
            (store.getEntry(alias, null) as? KeyStore.SecretKeyEntry)?.secretKey ?: run {
                KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE).apply {
                    init(
                        KeyGenParameterSpec.Builder(
                            alias,
                            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                        )
                            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                            .setKeySize(256)
                            .build(),
                    )
                }.generateKey()
            }
        } catch (_: Exception) { null }

        private fun sealWithAndroidKeyStore(material: ByteArray, alias: String): String? {
            var iv: ByteArray? = null
            var ciphertext: ByteArray? = null
            var sealed: ByteArray? = null
            return try {
                val cipher = Cipher.getInstance(TRANSFORM)
                cipher.init(Cipher.ENCRYPT_MODE, key(alias) ?: return null)
                iv = cipher.iv
                ciphertext = cipher.doFinal(material)
                sealed = ByteArray(iv.size + ciphertext.size)
                iv.copyInto(sealed, 0)
                ciphertext.copyInto(sealed, iv.size)
                Base64.encodeToString(sealed, Base64.NO_WRAP)
            } catch (_: Exception) { null }
            finally {
                iv?.fill(0); ciphertext?.fill(0); sealed?.fill(0)
            }
        }

        private fun openWithAndroidKeyStore(encoded: String, alias: String): ByteArray? {
            var raw: ByteArray? = null
            var iv: ByteArray? = null
            var ciphertext: ByteArray? = null
            return try {
                raw = Base64.decode(encoded, Base64.NO_WRAP)
                if (raw.size <= IV_SIZE) return null
                iv = raw.copyOfRange(0, IV_SIZE)
                ciphertext = raw.copyOfRange(IV_SIZE, raw.size)
                Cipher.getInstance(TRANSFORM).apply {
                    init(Cipher.DECRYPT_MODE, key(alias) ?: return null, GCMParameterSpec(TAG_BITS, iv))
                }.doFinal(ciphertext)
            } catch (_: Exception) { null }
            finally {
                raw?.fill(0); iv?.fill(0); ciphertext?.fill(0)
            }
        }
    }
}
