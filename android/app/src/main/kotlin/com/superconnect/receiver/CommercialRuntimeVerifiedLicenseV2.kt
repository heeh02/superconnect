package com.superconnect.receiver

import org.json.JSONArray
import org.json.JSONObject

internal enum class CommercialRuntimeLicenseValidity { Online, OfflineGrace }

/** Locally verified SC-LICENSE-v2 result emitted only by the SDK 1.3 C ABI. */
internal data class CommercialRuntimeVerifiedLicenseV2(
    val grant: CommercialRuntimeGrant,
    val entitledCapabilities: Set<String>,
    val capabilities: Set<String>,
    val unavailableCapabilities: Set<String>,
    val policyRevision: Long,
    val availabilityRevision: Long,
    val entitlementVersion: Long,
    val issuedAt: Long,
    val validUntil: Long,
    val offlineUntil: Long,
    val validity: CommercialRuntimeLicenseValidity,
) {
    fun matches(access: CommercialRuntimeAccessSnapshot): Boolean =
        capabilities == access.capabilities &&
            policyRevision == access.policyRevision &&
            entitlementVersion == access.entitlementVersion &&
            issuedAt == access.issuedAt &&
            validUntil == access.validUntil &&
            offlineUntil == access.offlineUntil

    companion object {
        private const val CONTRACT = "SC-LICENSE-V2-VERIFIED-C-v1"

        fun parse(fields: JSONObject): CommercialRuntimeVerifiedLicenseV2 {
            require(keys(fields) == setOf(
                "contract", "grant", "entitledCapabilities", "capabilities",
                "unavailableCapabilities", "policyRevision", "availabilityRevision",
                "entitlementVersion", "issuedAt", "validUntil", "offlineUntil", "validity",
            ))
            require(string(fields, "contract") == CONTRACT)
            val grant = when (string(fields, "grant")) {
                "supporter" -> CommercialRuntimeGrant.SUPPORTER
                "all-device" -> CommercialRuntimeGrant.ALL_DEVICE
                else -> error("verified Runtime grant is unsupported")
            }
            val entitled = capabilities(fields.getJSONArray("entitledCapabilities"))
            val effective = capabilities(fields.getJSONArray("capabilities"))
            val unavailable = capabilities(fields.getJSONArray("unavailableCapabilities"))
            require(effective.all { it in entitled })
            require(unavailable.all { it in entitled && it !in effective })
            val policyRevision = positiveLong(fields, "policyRevision")
            val availabilityRevision = positiveLong(fields, "availabilityRevision")
            val entitlementVersion = positiveLong(fields, "entitlementVersion")
            val issuedAt = positiveLong(fields, "issuedAt")
            val validUntil = positiveLong(fields, "validUntil")
            val offlineUntil = positiveLong(fields, "offlineUntil")
            require(policyRevision == CommercialRuntimeV2Authority.POLICY_REVISION)
            require(validUntil > issuedAt && offlineUntil >= validUntil)
            val validity = when (string(fields, "validity")) {
                "online" -> CommercialRuntimeLicenseValidity.Online
                "offline_grace" -> CommercialRuntimeLicenseValidity.OfflineGrace
                else -> error("verified Runtime validity is unsupported")
            }
            return CommercialRuntimeVerifiedLicenseV2(
                grant, entitled, effective, unavailable,
                policyRevision, availabilityRevision, entitlementVersion,
                issuedAt, validUntil, offlineUntil, validity,
            )
        }

        private fun capabilities(array: JSONArray): Set<String> {
            require(array.length() <= 32)
            val result = linkedSetOf<String>()
            repeat(array.length()) { index ->
                val value = array.get(index)
                require(value is String && commercialValidOpaque(value, 128))
                require(result.add(value))
            }
            return result
        }

        private fun string(fields: JSONObject, name: String): String {
            val value = fields.get(name)
            require(value is String && commercialValidOpaque(value, 512))
            return value
        }

        private fun positiveLong(fields: JSONObject, name: String): Long {
            val raw = fields.get(name)
            require(raw is Number)
            val text = raw.toString()
            require(text.matches(Regex("[1-9][0-9]*")))
            return text.toLongOrNull()?.takeIf { it > 0L }
                ?: error("verified Runtime integer out of range")
        }

        private fun keys(fields: JSONObject): Set<String> =
            fields.keys().asSequence().toSet()
    }
}
