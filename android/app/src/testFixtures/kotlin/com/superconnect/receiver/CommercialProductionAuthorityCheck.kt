package com.superconnect.receiver

import java.security.MessageDigest

private fun pinnedKey(): ByteArray = CommercialLicenseServiceWire.decodeBase64Url(
    CommercialProductionAuthority.PUBLIC_KEY_SEC1_BASE64URL,
    65,
    exact = true,
)

private fun stagingKey(): ByteArray = ByteArray(65) { if (it == 0) 4 else 1 }

private fun compactToken(kid: String): ByteArray {
    val header = CommercialLicenseServiceWire.encodeBase64Url(
        "{\"alg\":\"ES256\",\"typ\":\"SC-LICENSE-v1\",\"kid\":\"$kid\"}".toByteArray(),
    )
    return "$header.payload.signature".toByteArray()
}

fun main() {
    val key = pinnedKey()
    check(key.size == 65 && key[0] == 0x04.toByte())
    check(MessageDigest.getInstance("SHA-256").digest(key).joinToString("") { "%02x".format(it) } ==
        CommercialProductionAuthority.PUBLIC_KEY_SEC1_SHA256)

    val production = CommercialActivationConfiguration.create(
        CommercialProductionAuthority.SERVICE_ORIGIN,
        CommercialProductionAuthority.ISSUER,
        key,
    )
    check(production?.productionReady == true)
    check(checkNotNull(production).checkoutUrl == "${CommercialProductionAuthority.SERVICE_ORIGIN}/checkout")
    check(CommercialActivationConfiguration.create(
        CommercialProductionAuthority.SERVICE_ORIGIN,
        "https://wrong-issuer.example",
        key,
    )?.productionReady != true)
    check(CommercialActivationConfiguration.create(
        CommercialProductionAuthority.SERVICE_ORIGIN,
        CommercialProductionAuthority.ISSUER,
        stagingKey(),
    )?.productionReady != true)

    // Staging remains an explicit non-production exception and still requires the normal key shape.
    check(CommercialActivationConfiguration.create(
        "https://license.example",
        "issuer-v1",
        stagingKey(),
    )?.productionReady == true)

    check(CommercialGrantToken.hasPinnedKeyId(compactToken(CommercialProductionAuthority.LICENSE_KEY_ID)))
    check(!CommercialGrantToken.hasPinnedKeyId(compactToken("attacker-key")))
    val runtimeKeyId = CommercialProductionAuthority.RUNTIME_LICENSE_KEY_ID
    check(runtimeKeyId == "commercial-superconnect-production-1")
    check(CommercialGrantToken.hasPinnedKeyId(compactToken(runtimeKeyId), runtimeKeyId))
    check(!CommercialGrantToken.hasPinnedKeyId(
        compactToken(CommercialProductionAuthority.LICENSE_KEY_ID), runtimeKeyId,
    ))
    check(!CommercialGrantToken.hasPinnedKeyId(
        compactToken(runtimeKeyId), CommercialProductionAuthority.LICENSE_KEY_ID,
    ))
    check(!CommercialGrantToken.hasPinnedKeyId(
        CommercialLicenseServiceWire.encodeBase64Url(
            "{\"alg\":\"ES256\",\"typ\":\"SC-LICENSE-v1\",\"kid\":\"${CommercialProductionAuthority.LICENSE_KEY_ID}\",\"extra\":\"x\"}".toByteArray(),
        ).plus(".payload.signature").toByteArray(),
    ))
    println("android production authority and grant key-id contract ok")
}
