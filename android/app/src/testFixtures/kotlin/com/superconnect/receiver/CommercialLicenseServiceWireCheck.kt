package com.superconnect.receiver

fun main() {
    val appGallery = CommercialProviderReference.AppGallery("order-1", "token-1", "product-1")
    check(CommercialLicenseServiceWire.storeReference(appGallery) ==
        "{\"storefront\":\"appgallery\",\"application\":\"android\",\"purchaseOrderId\":\"order-1\",\"purchaseToken\":\"token-1\",\"productId\":\"product-1\"}")
    check(CommercialLicenseServiceWire.storeReference(
        CommercialProviderReference.ApprovedDirectCheckout("txn_01h04vsbhqc62t8hmd4z3b578c"),
    ) == "{\"storefront\":\"approved-direct-checkout\",\"checkoutSessionId\":\"txn_01h04vsbhqc62t8hmd4z3b578c\"}")

    val payment = CommercialLicenseServiceWire.paymentResponse(
        "{\"contract\":\"SC-LICENSE-HTTP-v1\",\"verified\":true," +
            "\"changed\":false,\"authenticatedServerTimeUnixSeconds\":2000000001}",
    )
    check(payment.verified && !payment.changed && payment.serverTimeUnixSeconds == 2_000_000_001L)
    check(runCatching {
        CommercialLicenseServiceWire.paymentResponse(
            "{\"contract\":\"SC-LICENSE-HTTP-v1\",\"verified\":true," +
                "\"changed\":false,\"authenticatedServerTimeUnixSeconds\":1," +
                "\"account\":\"attacker\"}",
        )
    }.isFailure)

    val nonce = ByteArray(32) { (it + 1).toByte() }
    val encodedNonce = CommercialLicenseServiceWire.encodeBase64Url(nonce)
    val challenge = CommercialLicenseServiceWire.challengeResponse(
        "{\"contract\":\"SC-LICENSE-HTTP-v1\",\"operation\":\"enroll\"," +
            "\"audience\":\"com.superconnect.receiver\",\"challengeId\":\"challenge-1\"," +
            "\"nonceBase64URL\":\"$encodedNonce\",\"expiresAtUnixSeconds\":2000000300," +
            "\"authenticatedServerTimeUnixSeconds\":2000000010}",
        CommercialDeviceOperation.ENROLL,
        "com.superconnect.receiver",
    )
    check(challenge.nonce.contentEquals(nonce))
    check(runCatching {
        CommercialLicenseServiceWire.challengeResponse(
            "{\"contract\":\"SC-LICENSE-HTTP-v1\",\"operation\":\"refresh\"," +
                "\"audience\":\"com.superconnect.receiver\",\"challengeId\":\"challenge-1\"," +
                "\"nonceBase64URL\":\"$encodedNonce\",\"expiresAtUnixSeconds\":2000000300," +
                "\"authenticatedServerTimeUnixSeconds\":2000000010}",
            CommercialDeviceOperation.ENROLL,
            "com.superconnect.receiver",
        )
    }.isFailure)
    nonce.fill(0)
    challenge.nonce.fill(0)
    println("android commercial license service wire ok")
}
