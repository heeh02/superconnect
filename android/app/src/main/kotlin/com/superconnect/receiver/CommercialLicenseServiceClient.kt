package com.superconnect.receiver

import android.content.Context
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.nio.charset.StandardCharsets
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.atomic.AtomicReference

/** Non-secret production trust anchors for the Android commercial composition. */
internal object CommercialProductionAuthority {
    const val SERVICE_ORIGIN = "https://license-superconnect.geminihe.org"
    const val ISSUER = SERVICE_ORIGIN
    const val LICENSE_KEY_ID = "license-key-v1"
    const val PUBLIC_KEY_SEC1_BASE64URL =
        "BKi7lXkWEqjWnqhkkN4b8xmrTOXIEgbjlNcClcghnvd2AXPj7HWak8e2BLavCtncqd0-EAPoDQJUxrpxxnCpGWY"
    // SHA-256 of the decoded 65-byte SEC1 point, retained for release evidence cross-checks.
    const val PUBLIC_KEY_SEC1_SHA256 =
        "82fc3b3b7fafaa727ee4d12d113c718ecd585bc4892f8b880bef0fa03e361ecf"

    // The Direct Runtime composition uses a separate, explicitly selected authority. Legacy Store
    // and email consumers continue to use LICENSE_KEY_ID and the authority above.
    const val RUNTIME_SERVICE_ORIGIN = "https://commercial.geminihe.org"
    const val RUNTIME_ISSUER = RUNTIME_SERVICE_ORIGIN
    const val RUNTIME_LICENSE_KEY_ID = "commercial-superconnect-production-1"
    const val RUNTIME_PUBLIC_KEY_SEC1_BASE64URL =
        "BMDUeXxJRgRWAnLKAh348RX-HjozXhc4mALIspf0IkbUMdhGdaK__N4FoxJTekGivL2Ga1ssC4mSZf9FnnwN_WI"
}

/** Non-secret production configuration injected by the Android composition root. */
internal data class CommercialActivationConfiguration(
    val serviceOrigin: String?,
    val issuer: String?,
    val audience: String?,
    val verificationKeySEC1: ByteArray?,
    val licenseKeyId: String = CommercialProductionAuthority.LICENSE_KEY_ID,
) {
    val productionReady: Boolean
        get() {
            val key = verificationKeySEC1
            val normalizedOrigin = serviceOrigin?.removeSuffix("/")
            val productionAuthorityMatches = normalizedOrigin != CommercialProductionAuthority.SERVICE_ORIGIN ||
                issuer == CommercialProductionAuthority.ISSUER && key != null &&
                    CommercialLicenseServiceWire.encodeBase64Url(key) ==
                        CommercialProductionAuthority.PUBLIC_KEY_SEC1_BASE64URL
            return validOrigin(serviceOrigin) && issuer?.let { commercialValidOpaque(it, 256) } == true &&
                audience == ANDROID_AUDIENCE &&
                key?.size == 65 && key[0] == 0x04.toByte() && productionAuthorityMatches
        }

    /** The direct APK opens only the fixed checkout route on the configured HTTPS origin. */
    val checkoutUrl: String?
        get() = serviceOrigin?.let { "$it/checkout" }.takeIf { productionReady }

    companion object {
        const val ANDROID_AUDIENCE = "com.superconnect.receiver"

        fun unconfigured() = CommercialActivationConfiguration(null, null, null, null)

        /** Release builds may inject non-secret endpoint/issuer/key resources; absent resources lock. */
        fun fromResources(context: Context): CommercialActivationConfiguration =
            fromResources(context, runtime = false)

        /** Direct Runtime reads a separate build-trusted authority; legacy resources remain intact. */
        fun fromRuntimeResources(context: Context): CommercialActivationConfiguration =
            fromResources(context, runtime = true)

        private fun fromResources(
            context: Context,
            runtime: Boolean,
        ): CommercialActivationConfiguration {
            val resources = context.resources
            val packageName = context.packageName
            fun text(name: String): String? {
                val id = resources.getIdentifier(name, "string", packageName)
                return id.takeIf { it != 0 }?.let { resources.getString(it) }
            }
            val prefix = if (runtime) "sc_commercial_runtime_" else "sc_commercial_"
            val origin = text("${prefix}service_origin") ?: return unconfigured()
            val issuer = text("${prefix}license_issuer") ?: return unconfigured()
            val encodedKey = text("${prefix}license_public_key") ?: return unconfigured()
            val key = runCatching { CommercialLicenseServiceWire.decodeBase64Url(encodedKey, 65, exact = true) }
                .getOrNull() ?: return unconfigured()
            val keyId = if (runtime) text("${prefix}license_key_id") ?: return unconfigured()
                else CommercialProductionAuthority.LICENSE_KEY_ID
            return create(origin, issuer, key, keyId) ?: unconfigured()
        }

        fun create(
            serviceOrigin: String,
            issuer: String,
            verificationKeySEC1: ByteArray,
            licenseKeyId: String = CommercialProductionAuthority.LICENSE_KEY_ID,
        ): CommercialActivationConfiguration? {
            val uri = runCatching { URI(serviceOrigin) }.getOrNull() ?: return null
            if (uri.scheme != "https" || uri.host.isNullOrBlank() || uri.userInfo != null ||
                uri.query != null || uri.fragment != null || uri.path.isNotEmpty() && uri.path != "/") {
                return null
            }
            if (!commercialValidOpaque(issuer, 256) ||
                !commercialValidOpaque(licenseKeyId, 128) ||
                verificationKeySEC1.size != 65 || verificationKeySEC1[0] != 0x04.toByte()) {
                return null
            }
            return CommercialActivationConfiguration(
                serviceOrigin = serviceOrigin.removeSuffix("/"),
                issuer = issuer,
                audience = ANDROID_AUDIENCE,
                verificationKeySEC1 = verificationKeySEC1.copyOf(),
                licenseKeyId = licenseKeyId,
            )
        }
    }
}

/**
 * Strict HTTPS effects for the account and license service. Store/direct adapters provide only an
 * opaque provider reference; this client never accepts an account, price, receipt or grant from UI.
 */
internal class CommercialLicenseServiceClient(
    private val configuration: CommercialActivationConfiguration,
    private val executor: java.util.concurrent.ExecutorService = Executors.newCachedThreadPool {
        Thread(it, "sc-commercial-http").apply { isDaemon = true }
    },
    private val connectTimeoutMs: Int = 10_000,
    private val readTimeoutMs: Int = 15_000,
    private val connectionFactory: (URL) -> HttpURLConnection = {
        it.openConnection() as HttpURLConnection
    },
) : CommercialActivationEffects, AutoCloseable {
    init { check(configuration.productionReady) { "commercial license configuration unavailable" } }

    private val tasks = ConcurrentHashMap<Long, Future<*>>()

    override fun requestEmailCode(
        request: CommercialEmailCodeRequest,
        operation: Long,
        complete: (Result<CommercialEmailCodeResponse>) -> Unit,
    ) = submit(operation, complete) {
        val response = postJson("/v1/account/email/code", request.toJson(), null, 1_024, 1_024, 202)
        CommercialEmailCodeResponse.fromJson(response) ?: error("email code response invalid")
    }

    override fun verifyEmailCode(
        request: CommercialEmailSessionRequest,
        operation: Long,
        complete: (Result<CommercialEmailSessionResponse>) -> Unit,
    ) = submit(operation, complete) {
        val response = postJson("/v1/account/email/session", request.toJson(), null, 1_024, 1_024, 200)
        CommercialEmailSessionResponse.fromJson(response) ?: error("email session response invalid")
    }

    override fun verifyPaymentOrRestore(
        session: CommercialAccountSession,
        reference: CommercialProviderReference,
        operation: Long,
        complete: (Result<CommercialPaymentVerification>) -> Unit,
    ) = submit(operation, complete) {
        val response = postJson(
            "/v1/store/verify", CommercialLicenseServiceWire.storeReference(reference),
            session.token, 8_192, 8_192, 200,
        )
        CommercialLicenseServiceWire.paymentResponse(response)
    }

    override fun requestDeviceChallenge(
        session: CommercialAccountSession,
        deviceOperation: CommercialDeviceOperation,
        operation: Long,
        complete: (Result<CommercialDeviceChallenge>) -> Unit,
    ) = submit(operation, complete) {
        val audience = requireNotNull(configuration.audience)
        val response = postJson(
            "/v1/device/challenge",
            CommercialLicenseServiceWire.challengeRequest(deviceOperation, audience),
            session.token, 1_024, 4_096, 200,
        )
        CommercialLicenseServiceWire.challengeResponse(response, deviceOperation, audience)
    }

    override fun enrollDevice(
        session: CommercialAccountSession,
        challenge: CommercialDeviceChallenge,
        proof: CommercialDeviceProof,
        operation: Long,
        complete: (Result<CommercialDeviceEnrollment>) -> Unit,
    ) = submit(operation, complete) {
        val body = try { CommercialLicenseServiceWire.proofRequest(challenge, proof) }
        finally { proof.close() }
        val response = postJson("/v1/device/enroll", body, session.token, 4_096, 8_192, 200)
        CommercialLicenseServiceWire.enrollmentResponse(response)
    }

    override fun refreshGrant(
        session: CommercialAccountSession,
        challenge: CommercialDeviceChallenge,
        proof: CommercialDeviceProof,
        operation: Long,
        complete: (Result<CommercialSignedGrant>) -> Unit,
    ) = submit(operation, complete) {
        val body = try { CommercialLicenseServiceWire.proofRequest(challenge, proof) }
        finally { proof.close() }
        val response = postJson("/v1/grants/refresh", body, session.token, 4_096, 8_192, 200)
        CommercialLicenseServiceWire.grantResponse(response)
    }

    override fun deleteAccount(
        session: CommercialAccountSession,
        operation: Long,
        complete: (Result<Unit>) -> Unit,
    ) = submit(operation, complete) {
        deleteAccountRequest(session.token)
    }

    override fun cancel(operation: Long) {
        tasks.remove(operation)?.cancel(true)
    }

    override fun close() {
        tasks.values.forEach { it.cancel(true) }
        tasks.clear()
        executor.shutdownNow()
    }

    private fun <T> submit(
        operation: Long,
        complete: (Result<T>) -> Unit,
        action: () -> T,
    ) {
        require(operation > 0)
        // An injected immediate executor may finish before submit() returns. The holder plus the
        // post-registration isDone check closes that window; conditional removal also prevents an
        // old completion from removing a newer Future if an operation identity is ever reused.
        val futureHolder = AtomicReference<Future<*>>(null)
        val future = executor.submit {
            val result = runCatching(action)
            futureHolder.get()?.let { tasks.remove(operation, it) }
            runCatching { complete(result) }
        }
        futureHolder.set(future)
        tasks.put(operation, future)?.cancel(true)
        if (future.isDone) tasks.remove(operation, future)
    }

    private fun postJson(
        path: String,
        body: String,
        bearer: String?,
        maximumRequestBytes: Int,
        maximumResponseBytes: Int,
        expectedStatus: Int,
    ): String {
        require(path.startsWith("/v1/") && path.none { it.isWhitespace() })
        val origin = requireNotNull(configuration.serviceOrigin)
        val url = URL(origin + path)
        check(url.protocol == "https") { "commercial service must use HTTPS" }
        val requestBytes = body.toByteArray(StandardCharsets.UTF_8)
        require(requestBytes.isNotEmpty() && requestBytes.size <= maximumRequestBytes)
        val connection = connectionFactory(url).apply {
            instanceFollowRedirects = false
            connectTimeout = connectTimeoutMs
            readTimeout = readTimeoutMs
            requestMethod = "POST"
            doOutput = true
            setRequestProperty("Content-Type", "application/json")
            setRequestProperty("Accept", "application/json")
            setRequestProperty("Cache-Control", "no-store")
            bearer?.let { setRequestProperty("Authorization", "Bearer $it") }
        }
        return try {
            connection.outputStream.use { it.write(requestBytes) }
            check(connection.responseCode == expectedStatus) { "commercial service status rejected" }
            val contentType = connection.contentType?.substringBefore(';')?.trim()?.lowercase()
            check(contentType == "application/json") { "commercial service content type rejected" }
            val responseBytes = connection.inputStream.use { readBounded(it, maximumResponseBytes) }
            try { responseBytes.toString(StandardCharsets.UTF_8) } finally { responseBytes.fill(0) }
        } finally {
            requestBytes.fill(0)
            connection.disconnect()
        }
    }

    private fun deleteAccountRequest(bearer: String) {
        val origin = requireNotNull(configuration.serviceOrigin)
        val url = URL(origin + "/v1/account/delete")
        check(url.protocol == "https") { "commercial service must use HTTPS" }
        val connection = connectionFactory(url)
        val requestBytes = "{\"confirm\":true}".toByteArray(StandardCharsets.UTF_8)
        try {
            connection.instanceFollowRedirects = false
            connection.connectTimeout = connectTimeoutMs
            connection.readTimeout = readTimeoutMs
            connection.requestMethod = "POST"
            connection.doOutput = true
            connection.setRequestProperty("Content-Type", "application/json")
            connection.setRequestProperty("Accept", "application/json")
            connection.setRequestProperty("Cache-Control", "no-store")
            connection.setRequestProperty("Authorization", "Bearer $bearer")
            connection.outputStream.use { it.write(requestBytes) }
            check(connection.responseCode == 204) { "account deletion status rejected" }
            check(connection.contentLength <= 0) { "account deletion response must be empty" }
            connection.inputStream.use { check(it.read() < 0) { "account deletion response must be empty" } }
        } finally {
            requestBytes.fill(0)
            connection.disconnect()
        }
    }

    private fun readBounded(input: java.io.InputStream, maximum: Int): ByteArray {
        val result = ByteArrayOutputStream(maximum.coerceAtMost(8_192))
        val buffer = ByteArray(1_024)
        try {
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                result.write(buffer, 0, count)
                check(result.size() <= maximum)
            }
            return result.toByteArray()
        } finally {
            buffer.fill(0)
            result.reset()
        }
    }
}

/** No provider/service configuration is a hard lock, never a local self-grant. */
internal object UnconfiguredCommercialActivationEffects : CommercialActivationEffects {
    private fun <T> unavailable(complete: (Result<T>) -> Unit) {
        complete(Result.failure(IllegalStateException("commercial activation unavailable")))
    }

    override fun requestEmailCode(
        request: CommercialEmailCodeRequest,
        operation: Long,
        complete: (Result<CommercialEmailCodeResponse>) -> Unit,
    ) = unavailable(complete)

    override fun verifyEmailCode(
        request: CommercialEmailSessionRequest,
        operation: Long,
        complete: (Result<CommercialEmailSessionResponse>) -> Unit,
    ) = unavailable(complete)

    override fun verifyPaymentOrRestore(
        session: CommercialAccountSession,
        reference: CommercialProviderReference,
        operation: Long,
        complete: (Result<CommercialPaymentVerification>) -> Unit,
    ) = unavailable(complete)

    override fun requestDeviceChallenge(
        session: CommercialAccountSession,
        deviceOperation: CommercialDeviceOperation,
        operation: Long,
        complete: (Result<CommercialDeviceChallenge>) -> Unit,
    ) = unavailable(complete)

    override fun enrollDevice(
        session: CommercialAccountSession,
        challenge: CommercialDeviceChallenge,
        proof: CommercialDeviceProof,
        operation: Long,
        complete: (Result<CommercialDeviceEnrollment>) -> Unit,
    ) { proof.close(); unavailable(complete) }

    override fun refreshGrant(
        session: CommercialAccountSession,
        challenge: CommercialDeviceChallenge,
        proof: CommercialDeviceProof,
        operation: Long,
        complete: (Result<CommercialSignedGrant>) -> Unit,
    ) { proof.close(); unavailable(complete) }

    override fun deleteAccount(
        session: CommercialAccountSession,
        operation: Long,
        complete: (Result<Unit>) -> Unit,
    ) = unavailable(complete)

    override fun cancel(operation: Long) = Unit
}

private fun validOrigin(value: String?): Boolean {
    if (value.isNullOrBlank()) return false
    val uri = runCatching { URI(value) }.getOrNull() ?: return false
    return uri.scheme == "https" && !uri.host.isNullOrBlank() && uri.userInfo == null &&
        uri.query == null && uri.fragment == null && (uri.path.isEmpty() || uri.path == "/")
}
