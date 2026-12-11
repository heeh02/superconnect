package com.superconnect.receiver

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.SecureRandom
import java.security.Signature
import java.security.spec.ECGenParameterSpec

/**
 * AndroidKeyStore-backed P-256 identity for SC-DEVICE-PROOF-v1. This key is deliberately unrelated to
 * DeviceInfo.peerId: a preferences UUID is not a commercial device credential.
 */
internal class CommercialDeviceKeyStore(
    private val alias: String = DEFAULT_ALIAS,
    private val appContext: Context? = null,
) {
    constructor(context: Context, alias: String = DEFAULT_ALIAS) : this(
        alias = alias, appContext = context.applicationContext,
    )

    init { require(alias.isNotBlank()) }

    fun publicKeySEC1(): ByteArray = CommercialDeviceKeyMaterial.publicKeySEC1(keyPair().public as java.security.interfaces.ECPublicKey)

    fun thumbprint(): ByteArray {
        val publicKey = publicKeySEC1()
        return try { CommercialDeviceKeyMaterial.thumbprint(publicKey) } finally { publicKey.fill(0) }
    }

    fun sign(challenge: CommercialDeviceChallenge): CommercialDeviceProof {
        val key = keyPair()
        val publicKey = CommercialDeviceKeyMaterial.publicKeySEC1(
            key.public as java.security.interfaces.ECPublicKey,
        )
        val message = CommercialDeviceKeyMaterial.proofMessage(challenge, publicKey)
        return try {
            val signature = Signature.getInstance(SIGNATURE_ALGORITHM)
            signature.initSign(key.private)
            signature.update(message)
            CommercialDeviceProof(publicKey, signature.sign())
        } catch (error: Throwable) {
            publicKey.fill(0)
            throw error
        } finally {
            message.fill(0)
        }
    }

    /** Signs bytes returned by the pinned SDK canonical-proof helper. */
    fun signRuntimeCanonicalMessage(message: ByteArray): CommercialDeviceProof {
        require(message.isNotEmpty() && message.size <= MAX_RUNTIME_PAYLOAD_BYTES)
        val key = keyPair()
        val publicKey = CommercialDeviceKeyMaterial.publicKeySEC1(
            key.public as java.security.interfaces.ECPublicKey,
        )
        return try {
            val signature = Signature.getInstance(SIGNATURE_ALGORITHM)
            signature.initSign(key.private)
            signature.update(message)
            CommercialDeviceProof(publicKey, signature.sign())
        } catch (error: Throwable) {
            publicKey.fill(0)
            throw error
        }
    }

    /** A random installation owner persisted beside the AndroidKeyStore key. */
    fun runtimeInstallationId(): String {
        val context = appContext ?: error("runtime installation owner requires a Context")
        val publicKey = publicKeySEC1()
        val thumbprint = try { CommercialDeviceKeyMaterial.thumbprint(publicKey) }
        finally { publicKey.fill(0) }
        val preferences = context.getSharedPreferences(INSTALLATION_PREFS, Context.MODE_PRIVATE)
        val oldId = preferences.getString(INSTALLATION_ID, null)
        val oldThumbprint = preferences.getString(INSTALLATION_THUMBPRINT, null)
        val unchanged = runCatching {
            oldId != null && oldThumbprint != null &&
                CommercialLicenseServiceWire.decodeBase64Url(oldThumbprint, 32, exact = true)
                    .contentEquals(thumbprint) &&
                CommercialLicenseServiceWire.decodeBase64Url(oldId, 32, exact = true).size == 32
        }.getOrDefault(false)
        if (unchanged) {
            thumbprint.fill(0)
            return oldId!!
        }
        val random = ByteArray(INSTALLATION_ID_BYTES)
        return try {
            SecureRandom().nextBytes(random)
            val id = CommercialLicenseServiceWire.encodeBase64Url(random)
            val encodedThumbprint = CommercialLicenseServiceWire.encodeBase64Url(thumbprint)
            check(preferences.edit()
                .putString(INSTALLATION_ID, id)
                .putString(INSTALLATION_THUMBPRINT, encodedThumbprint)
                .commit()) { "commercial runtime installation identity could not be persisted" }
            id
        } finally {
            random.fill(0)
            thumbprint.fill(0)
        }
    }

    private fun keyPair(): KeyPair {
        val store = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        val privateKey = store.getKey(alias, null) as? java.security.PrivateKey
        val certificate = store.getCertificate(alias)
        if (privateKey != null && certificate != null) return KeyPair(certificate.publicKey, privateKey)
        check(privateKey == null && certificate == null) { "commercial device key is incomplete" }
        val generator = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, ANDROID_KEYSTORE)
        generator.initialize(
            KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_SIGN)
                .setAlgorithmParameterSpec(ECGenParameterSpec(CURVE))
                .setDigests(KeyProperties.DIGEST_SHA256)
                .build(),
        )
        return generator.generateKeyPair()
    }

    companion object {
        const val DEFAULT_ALIAS = "sc_commercial_device_p256_v1"
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val CURVE = "secp256r1"
        private const val SIGNATURE_ALGORITHM = "SHA256withECDSA"
        private const val MAX_RUNTIME_PAYLOAD_BYTES = 32 * 1024
        private const val INSTALLATION_ID_BYTES = 32
        private const val INSTALLATION_PREFS = "sc_commercial_runtime_identity_v1"
        private const val INSTALLATION_ID = "installation_id"
        private const val INSTALLATION_THUMBPRINT = "key_thumbprint"
    }
}
