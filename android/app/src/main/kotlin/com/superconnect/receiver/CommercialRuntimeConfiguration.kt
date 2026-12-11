package com.superconnect.receiver

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.net.URI
import java.nio.charset.StandardCharsets

/** Current public trust inputs from commercial/sdk/config-successor-v2.json. */
internal object CommercialRuntimeV2Authority {
    const val CONTRACT = "COMMERCIAL-SDK-C-v1"
    const val APPLICATION_ID = "superconnect"
    const val CLIENT_TARGET_ID = "superconnect.android.direct"
    const val SDK_NAME = "commercial-sdk-c"
    const val SDK_VERSION = "1.3.0"
    const val SDK_PLATFORM = "android"
    const val TOKEN_TYPE = "SC-LICENSE-v2"
    const val ANDROID_AUDIENCE = "com.superconnect.receiver"
    const val POLICY_REVISION = 2L
    // Exact successor input values only; this does not approve a key rotation schedule.
    const val SOURCE_ADOPTION_VERIFY_FROM = 1L
    const val SOURCE_ADOPTION_VERIFY_UNTIL = 4_102_444_800L

    const val PRODUCTION_ORIGIN = "https://commercial.geminihe.org"
    const val PRODUCTION_KEY_ID = "commercial-superconnect-production-1"
    const val PRODUCTION_KEY_SEC1_BASE64URL =
        "BMDUeXxJRgRWAnLKAh348RX-HjozXhc4mALIspf0IkbUMdhGdaK__N4FoxJTekGivL2Ga1ssC4mSZf9FnnwN_WI"

    const val SANDBOX_ORIGIN = "https://sandbox-commercial.geminihe.org"
    const val SANDBOX_KEY_ID = "commercial-superconnect-sandbox-1"
    const val SANDBOX_KEY_SEC1_BASE64URL =
        "BM2dLkAoqgnUZ_4d0W2sNvQCZR3UlihzhGpUr6v_H7BbkKT0_A4jyoONegsgkindEfTyAHZ_gWFL_r2I-MsL2Mk"

    data class Pin(val origin: String, val keyId: String, val keySEC1Base64Url: String)

    fun pin(environment: String): Pin = when (environment) {
        "production" -> Pin(PRODUCTION_ORIGIN, PRODUCTION_KEY_ID, PRODUCTION_KEY_SEC1_BASE64URL)
        "sandbox" -> Pin(SANDBOX_ORIGIN, SANDBOX_KEY_ID, SANDBOX_KEY_SEC1_BASE64URL)
        else -> error("unsupported Direct Runtime environment")
    }
}

internal data class CommercialRuntimeV2VerificationKey(
    val keyId: String,
    val publicKeySEC1Base64Url: String,
    val verifyFrom: Long,
    val verifyUntil: Long,
) {
    fun toJson(): String = "{" +
        "\"keyId\":${commercialJsonString(keyId)}," +
        "\"publicKeySec1Base64Url\":${commercialJsonString(publicKeySEC1Base64Url)}," +
        "\"verifyFrom\":$verifyFrom," +
        "\"verifyUntil\":$verifyUntil}"
}

internal data class CommercialRuntimeV2Trust(
    val tokenType: String,
    val issuer: String,
    val audience: String,
    val policyRevision: Long,
    val verificationKeys: List<CommercialRuntimeV2VerificationKey>,
) {
    fun toJson(): String = "{" +
        "\"tokenType\":${commercialJsonString(tokenType)}," +
        "\"issuer\":${commercialJsonString(issuer)}," +
        "\"audience\":${commercialJsonString(audience)}," +
        "\"policyRevision\":$policyRevision," +
        "\"verificationKeys\":[${verificationKeys.joinToString(",") { it.toJson() }}]}"
}

/** Operator-owned COMMERCIAL-SDK-C-v1 config. Device identity is injected at client creation. */
internal data class CommercialRuntimeConfiguration(
    val serviceOrigin: String,
    val applicationId: String,
    val clientTargetId: String,
    val environment: String,
    val sdkName: String,
    val sdkVersion: String,
    val trustedHostedFlowOrigins: List<String>,
    val licenseV2Trust: CommercialRuntimeV2Trust,
) {
    fun toJson(installationId: String, publicKeyThumbprint: ByteArray): String {
        require(commercialValidOpaque(installationId, 256))
        require(publicKeyThumbprint.size == 32)
        val origins = trustedHostedFlowOrigins.joinToString(",") { commercialJsonString(it) }
        return "{" +
            "\"contract\":${commercialJsonString(CommercialRuntimeV2Authority.CONTRACT)}," +
            "\"serviceOrigin\":${commercialJsonString(serviceOrigin)}," +
            "\"applicationId\":${commercialJsonString(applicationId)}," +
            "\"clientTargetId\":${commercialJsonString(clientTargetId)}," +
            "\"environment\":${commercialJsonString(environment)}," +
            "\"sdk\":{" +
                "\"name\":${commercialJsonString(sdkName)}," +
                "\"version\":${commercialJsonString(sdkVersion)}," +
                "\"platform\":${commercialJsonString(CommercialRuntimeV2Authority.SDK_PLATFORM)}}," +
            "\"device\":{" +
                "\"installationId\":${commercialJsonString(installationId)}," +
                "\"publicKeyThumbprint\":${commercialJsonString(
                    CommercialLicenseServiceWire.encodeBase64Url(publicKeyThumbprint),
                )}}," +
            "\"trustedHostedFlowOrigins\":[${origins}]," +
            "\"licenseV2Trust\":${licenseV2Trust.toJson()}}"
    }

    companion object {
        const val ASSET_NAME = "commercial-runtime-config.json"
        private const val MAX_BYTES = 16 * 1024

        /** Absent asset is reported separately; a present but invalid asset is a hard lock. */
        fun fromAssets(context: Context): Result<CommercialRuntimeConfiguration?> {
            val bytes = try {
                context.assets.open(ASSET_NAME).use { input ->
                    val output = ByteArrayOutputStream()
                    val buffer = ByteArray(1024)
                    var total = 0
                    while (true) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        total += read
                        require(total <= MAX_BYTES) { "runtime config too large" }
                        output.write(buffer, 0, read)
                    }
                    output.toByteArray()
                }
            } catch (_: java.io.FileNotFoundException) {
                return Result.success(null)
            } catch (error: Throwable) {
                return Result.failure(error)
            }
            return try {
                val source = bytes.toString(StandardCharsets.UTF_8)
                require(source.toByteArray(StandardCharsets.UTF_8).contentEquals(bytes)) {
                    "runtime config is not valid UTF-8"
                }
                Result.success(parseOperatorJson(source))
            } catch (error: Throwable) {
                Result.failure(error)
            } finally {
                bytes.fill(0)
            }
        }

        /** Strict parser is shared with host fixtures so they exercise the product config path. */
        fun parseOperatorJson(source: String): CommercialRuntimeConfiguration {
            val encoded = source.toByteArray(StandardCharsets.UTF_8)
            require(encoded.size in 1..MAX_BYTES) { "runtime config size invalid" }
            val fields = JSONObject(source)
            require(keys(fields) == setOf(
                "contract", "serviceOrigin", "applicationId", "clientTargetId", "environment",
                "sdk", "trustedHostedFlowOrigins", "licenseV2Trust",
            )) { "runtime config fields mismatch" }
            require(string(fields, "contract") == CommercialRuntimeV2Authority.CONTRACT)
            val serviceOrigin = origin(string(fields, "serviceOrigin"))
            val applicationId = string(fields, "applicationId", 128)
            val clientTargetId = string(fields, "clientTargetId", 128)
            val environment = string(fields, "environment")
            val pin = CommercialRuntimeV2Authority.pin(environment)
            require(serviceOrigin == pin.origin) { "runtime service environment mismatch" }
            val sdk = fields.getJSONObject("sdk")
            require(keys(sdk) == setOf("name", "version", "platform"))
            val sdkName = string(sdk, "name")
            val sdkVersion = string(sdk, "version")
            val sdkPlatform = string(sdk, "platform")
            require(CommercialRuntimePolicy.acceptsDirectSdkIdentity(
                applicationId, clientTargetId, sdkName, sdkVersion, sdkPlatform,
            )) { "runtime Direct SDK identity mismatch" }
            val origins = origins(fields.getJSONArray("trustedHostedFlowOrigins"))
            require(origins == listOf(serviceOrigin)) { "runtime hosted origins mismatch" }
            val trust = parseTrust(fields.getJSONObject("licenseV2Trust"), pin, serviceOrigin)
            return CommercialRuntimeConfiguration(
                serviceOrigin, applicationId, clientTargetId, environment,
                sdkName, sdkVersion, origins, trust,
            )
        }

        private fun parseTrust(
            fields: JSONObject,
            pin: CommercialRuntimeV2Authority.Pin,
            serviceOrigin: String,
        ): CommercialRuntimeV2Trust {
            require(keys(fields) == setOf(
                "tokenType", "issuer", "audience", "policyRevision", "verificationKeys",
            )) { "runtime v2 trust fields mismatch" }
            val tokenType = string(fields, "tokenType")
            val issuer = origin(string(fields, "issuer"))
            val audience = string(fields, "audience", 256)
            val policyRevision = positiveLong(fields, "policyRevision")
            require(tokenType == CommercialRuntimeV2Authority.TOKEN_TYPE)
            require(issuer == serviceOrigin && audience == CommercialRuntimeV2Authority.ANDROID_AUDIENCE)
            require(policyRevision == CommercialRuntimeV2Authority.POLICY_REVISION)
            val keyArray = fields.getJSONArray("verificationKeys")
            require(keyArray.length() == 1)
            val keyFields = keyArray.getJSONObject(0)
            require(keys(keyFields) == setOf(
                "keyId", "publicKeySec1Base64Url", "verifyFrom", "verifyUntil",
            ))
            val keyId = string(keyFields, "keyId", 128)
            val encodedKey = string(keyFields, "publicKeySec1Base64Url", 128)
            val verifyFrom = positiveLong(keyFields, "verifyFrom")
            val verifyUntil = positiveLong(keyFields, "verifyUntil")
            require(keyId == pin.keyId && encodedKey == pin.keySEC1Base64Url) {
                "runtime v2 verification key mismatch"
            }
            require(verifyFrom == CommercialRuntimeV2Authority.SOURCE_ADOPTION_VERIFY_FROM &&
                verifyUntil == CommercialRuntimeV2Authority.SOURCE_ADOPTION_VERIFY_UNTIL) {
                "runtime v2 verification window mismatch"
            }
            val decoded = CommercialLicenseServiceWire.decodeBase64Url(encodedKey, 65, exact = true)
            try {
                require(decoded[0] == 0x04.toByte())
                require(CommercialLicenseServiceWire.encodeBase64Url(decoded) == encodedKey)
            } finally {
                decoded.fill(0)
            }
            return CommercialRuntimeV2Trust(
                tokenType, issuer, audience, policyRevision,
                listOf(CommercialRuntimeV2VerificationKey(keyId, encodedKey, verifyFrom, verifyUntil)),
            )
        }

        private fun origins(array: JSONArray): List<String> {
            require(array.length() == 1)
            return listOf(origin(array.getString(0)))
        }

        private fun origin(value: String): String {
            val uri = URI(value)
            require(uri.scheme == "https" && !uri.host.isNullOrBlank())
            require(uri.userInfo == null && uri.port == -1 && uri.query == null && uri.fragment == null)
            require(uri.path.isNullOrEmpty() || uri.path == "/")
            val canonical = "https://${uri.host.lowercase()}"
            require(value == canonical || value == "$canonical/")
            return canonical
        }

        private fun string(fields: JSONObject, name: String, maximumBytes: Int = 512): String {
            val value = fields.get(name)
            require(value is String && commercialValidOpaque(value, maximumBytes))
            return value
        }

        private fun positiveLong(fields: JSONObject, name: String): Long {
            val raw = fields.get(name)
            require(raw is Number)
            val text = raw.toString()
            require(text.matches(Regex("[1-9][0-9]*")))
            return text.toLongOrNull()?.takeIf { it > 0L }
                ?: error("runtime integer out of range")
        }

        private fun keys(fields: JSONObject): Set<String> =
            fields.keys().asSequence().toSet()
    }
}
