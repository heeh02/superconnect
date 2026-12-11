package com.superconnect.receiver

import org.json.JSONArray
import org.json.JSONObject
import java.net.URI

internal sealed interface CommercialRuntimeNextAction {
    data class OpenHostedUrl(val url: String, val expiresAt: Long) : CommercialRuntimeNextAction
    data class SignDeviceChallenge(
        val challengeId: String,
        val payloadBase64Url: String,
        val expiresAt: Long,
    ) : CommercialRuntimeNextAction
    object Wait : CommercialRuntimeNextAction
    object Complete : CommercialRuntimeNextAction
    data class UpgradeSdk(val minimumVersion: String) : CommercialRuntimeNextAction
}

internal data class CommercialRuntimeAccessSnapshot(
    val applicationId: String,
    val clientTargetId: String,
    val status: String,
    val capabilities: Set<String>,
    val issuedAt: Long,
    val validUntil: Long?,
    val offlineUntil: Long?,
    val entitlementVersion: Long,
    val policyRevision: Long,
    val safeReasonCode: String?,
    val licenseEnvelope: String?,
)

internal data class CommercialRuntimeOutcome(
    val runtimeSessionId: String,
    val sessionVersion: Long,
    val state: String,
    val access: CommercialRuntimeAccessSnapshot,
    val nextAction: CommercialRuntimeNextAction,
    val verifiedLicenseV2: CommercialRuntimeVerifiedLicenseV2?,
) {
    companion object {
        private const val MAX_BYTES = 64 * 1024
        private const val MAX_STRING_BYTES = 4_096

        fun parse(source: String): CommercialRuntimeOutcome? = runCatching {
            require(source.toByteArray(Charsets.UTF_8).size in 1..MAX_BYTES)
            val root = JSONObject(source)
            val baseKeys = setOf(
                "contract", "runtimeSessionId", "sessionVersion", "state", "access", "nextAction",
            )
            require(keys(root) == baseKeys || keys(root) == baseKeys + "resumeAfterMilliseconds" ||
                keys(root) == baseKeys + "verifiedLicenseV2" ||
                keys(root) == baseKeys + setOf("resumeAfterMilliseconds", "verifiedLicenseV2"))
            require(string(root, "contract") == "COMMERCIAL-SDK-C-OUTCOME-v1")
            val runtimeSessionId = string(root, "runtimeSessionId")
            val sessionVersion = positiveLong(root, "sessionVersion")
            val state = string(root, "state")
            val accessObject = root.getJSONObject("access")
            require(keys(accessObject) == setOf(
                "applicationId", "clientTargetId", "status", "capabilities", "issuedAt",
                "validUntil", "offlineUntil", "entitlementVersion", "policyRevision",
                "safeReasonCode", "deviceId", "licenseEnvelope",
            ))
            val applicationId = string(accessObject, "applicationId", 128)
            val clientTargetId = string(accessObject, "clientTargetId", 128)
            val status = string(accessObject, "status")
            require(status in setOf("locked", "active", "grace", "revoked"))
            val capabilities = capabilities(accessObject.getJSONArray("capabilities"))
            val issuedAt = positiveLong(accessObject, "issuedAt")
            val validUntil = optionalLong(accessObject, "validUntil")
            val offlineUntil = optionalLong(accessObject, "offlineUntil")
            val entitlementVersion = nonNegativeLong(accessObject, "entitlementVersion")
            val policyRevision = nonNegativeLong(accessObject, "policyRevision")
            optionalString(accessObject, "safeReasonCode", 128)
            optionalString(accessObject, "deviceId", 256)
            val licenseEnvelope = optionalString(accessObject, "licenseEnvelope", 4_096)
            val access = CommercialRuntimeAccessSnapshot(
                applicationId, clientTargetId, status, capabilities, issuedAt,
                validUntil, offlineUntil, entitlementVersion, policyRevision,
                optionalString(accessObject, "safeReasonCode", 128), licenseEnvelope,
            )
            val verifiedLicense = if (root.has("verifiedLicenseV2")) {
                val value = root.get("verifiedLicenseV2")
                require(value is JSONObject)
                CommercialRuntimeVerifiedLicenseV2.parse(value)
            } else null
            if (status == "active" || status == "grace") {
                require(licenseEnvelope != null)
                require(verifiedLicense != null)
                require(verifiedLicense.matches(access))
                require(verifiedLicense.validity ==
                    if (status == "active") CommercialRuntimeLicenseValidity.Online
                    else CommercialRuntimeLicenseValidity.OfflineGrace)
            } else {
                require(verifiedLicense == null)
            }
            val nextAction = nextAction(root.getJSONObject("nextAction"))
            if (root.has("resumeAfterMilliseconds")) {
                val value = root.get("resumeAfterMilliseconds")
                if (value != JSONObject.NULL) {
                    require(value is Number && value.toLong() in 50..60_000 &&
                        value.toDouble() == value.toLong().toDouble())
                }
            }
            CommercialRuntimeOutcome(
                runtimeSessionId, sessionVersion, state, access, nextAction, verifiedLicense,
            )
        }.getOrNull()

        private fun nextAction(value: JSONObject): CommercialRuntimeNextAction {
            val type = string(value, "type")
            return when (type) {
                "open_hosted_url" -> {
                    require(keys(value) == setOf("type", "url", "expiresAt"))
                    val url = string(value, "url", 2_048)
                    val uri = URI(url)
                    require(uri.scheme == "https" && !uri.host.isNullOrBlank())
                    require(uri.userInfo == null && uri.fragment == null)
                    CommercialRuntimeNextAction.OpenHostedUrl(url, positiveLong(value, "expiresAt"))
                }
                "sign_device_challenge" -> {
                    require(keys(value) == setOf("type", "challengeId", "payloadBase64url", "expiresAt"))
                    val challengeId = string(value, "challengeId")
                    val payload = string(value, "payloadBase64url", 32 * 1024)
                    require(payload.length % 4 != 1 && payload.all { it in BASE64_URL_ALPHABET })
                    require(payload.isNotEmpty())
                    CommercialRuntimeNextAction.SignDeviceChallenge(
                        challengeId, payload, positiveLong(value, "expiresAt"),
                    )
                }
                "wait" -> { require(keys(value) == setOf("type")); CommercialRuntimeNextAction.Wait }
                "complete" -> { require(keys(value) == setOf("type")); CommercialRuntimeNextAction.Complete }
                "upgrade_sdk" -> {
                    require(keys(value) == setOf("type", "minimumVersion"))
                    CommercialRuntimeNextAction.UpgradeSdk(string(value, "minimumVersion", 64))
                }
                else -> error("unknown runtime next action")
            }
        }

        private fun capabilities(value: JSONArray): Set<String> {
            require(value.length() <= 32)
            val result = linkedSetOf<String>()
            repeat(value.length()) { index ->
                val capability = value.get(index)
                require(capability is String && commercialValidOpaque(capability, 128))
                require(result.add(capability))
            }
            return result
        }

        private fun string(value: JSONObject, name: String, maximumBytes: Int = MAX_STRING_BYTES): String {
            val result = value.get(name)
            require(result is String && commercialValidOpaque(result, maximumBytes))
            return result
        }

        private fun optionalString(value: JSONObject, name: String, maximumBytes: Int): String? {
            val result = value.get(name)
            if (result == JSONObject.NULL) return null
            require(result is String && commercialValidOpaque(result, maximumBytes))
            return result
        }

        private fun positiveLong(value: JSONObject, name: String): Long {
            val result = nonNegativeLong(value, name)
            require(result > 0)
            return result
        }

        private fun nonNegativeLong(value: JSONObject, name: String): Long {
            val raw = value.get(name)
            require(raw is Number)
            val text = raw.toString()
            require(text.matches(Regex("0|[1-9][0-9]*")))
            return text.toLongOrNull()?.takeIf { it >= 0L }
                ?: error("Runtime integer out of range")
        }

        private fun optionalLong(value: JSONObject, name: String): Long? =
            if (value.get(name) == JSONObject.NULL) null else nonNegativeLong(value, name)

        private fun keys(value: JSONObject): Set<String> = value.keys().asSequence().toSet()
        private const val BASE64_URL_ALPHABET =
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
    }
}
