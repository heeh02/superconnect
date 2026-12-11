package com.superconnect.receiver

import java.nio.charset.StandardCharsets

/** Strict account-free JSON DTOs for SC-LICENSE-HTTP-v1. */
internal object CommercialLicenseServiceWire {
    const val CONTRACT = "SC-LICENSE-HTTP-v1"

    fun paymentResponse(source: String): CommercialPaymentVerification {
        val fields = CommercialStrictJsonObject.parse(source, MAX_RESULT_BYTES)
        require(fields.keys == setOf("contract", "verified", "changed", "authenticatedServerTimeUnixSeconds"))
        require(fields.string("contract") == CONTRACT)
        return CommercialPaymentVerification(
            verified = fields.boolean("verified"),
            changed = fields.boolean("changed"),
            serverTimeUnixSeconds = fields.long("authenticatedServerTimeUnixSeconds"),
        )
    }

    fun storeReference(reference: CommercialProviderReference): String = when (reference) {
        is CommercialProviderReference.AppGallery -> "{" +
            "\"storefront\":\"appgallery\",\"application\":\"android\"," +
            "\"purchaseOrderId\":${commercialJsonString(reference.purchaseOrderId)}," +
            "\"purchaseToken\":${commercialJsonString(reference.purchaseToken)}," +
            "\"productId\":${commercialJsonString(reference.productId)}}"
        is CommercialProviderReference.ApprovedDirectCheckout -> "{" +
            "\"storefront\":\"approved-direct-checkout\",\"checkoutSessionId\":" +
            commercialJsonString(reference.checkoutSessionId) + "}"
    }

    fun challengeRequest(operation: CommercialDeviceOperation, audience: String): String {
        require(commercialValidOpaque(audience))
        return "{\"operation\":${commercialJsonString(operation.wireValue)}," +
            "\"audience\":${commercialJsonString(audience)}}"
    }

    fun challengeResponse(
        source: String,
        expectedOperation: CommercialDeviceOperation,
        expectedAudience: String,
    ): CommercialDeviceChallenge {
        val fields = CommercialStrictJsonObject.parse(source, MAX_CHALLENGE_BYTES)
        require(fields.keys == setOf(
            "contract", "operation", "audience", "challengeId", "nonceBase64URL",
            "expiresAtUnixSeconds", "authenticatedServerTimeUnixSeconds",
        ))
        require(fields.string("contract") == CONTRACT)
        require(fields.string("operation") == expectedOperation.wireValue)
        require(fields.string("audience") == expectedAudience)
        val nonce = decodeBase64Url(fields.string("nonceBase64URL"), 32, exact = true)
        require(nonce.any { it != 0.toByte() })
        val serverTime = fields.long("authenticatedServerTimeUnixSeconds")
        val expires = fields.long("expiresAtUnixSeconds")
        require(serverTime > 0 && expires > serverTime && expires - serverTime <= 300)
        return CommercialDeviceChallenge(
            operation = expectedOperation,
            audience = expectedAudience,
            challengeId = fields.string("challengeId"),
            nonce = nonce,
            expiresAtUnixSeconds = expires,
            serverTimeUnixSeconds = serverTime,
        )
    }

    fun proofRequest(challenge: CommercialDeviceChallenge, proof: CommercialDeviceProof): String {
        require(proof.publicKeySEC1.size == 65 && proof.publicKeySEC1[0] == 0x04.toByte())
        require(proof.signatureDER.isNotEmpty() && proof.signatureDER.size <= 80)
        require(proof.signatureDER[0] == 0x30.toByte())
        return "{" +
            "\"challengeId\":${commercialJsonString(challenge.challengeId)}," +
            "\"publicKeySEC1Base64URL\":${commercialJsonString(encodeBase64Url(proof.publicKeySEC1))}," +
            "\"signatureDERBase64URL\":${commercialJsonString(encodeBase64Url(proof.signatureDER))}}"
    }

    fun enrollmentResponse(source: String): CommercialDeviceEnrollment {
        val fields = CommercialStrictJsonObject.parse(source, MAX_RESULT_BYTES)
        require(fields.keys == setOf(
            "contract", "deviceKeyThumbprintBase64URL", "changed",
            "authenticatedServerTimeUnixSeconds",
        ))
        require(fields.string("contract") == CONTRACT)
        val thumbprint = decodeBase64Url(fields.string("deviceKeyThumbprintBase64URL"), 32, exact = true)
        require(thumbprint.any { it != 0.toByte() })
        return CommercialDeviceEnrollment(
            thumbprint = thumbprint,
            changed = fields.boolean("changed"),
            serverTimeUnixSeconds = fields.long("authenticatedServerTimeUnixSeconds"),
        )
    }

    fun grantResponse(source: String): CommercialSignedGrant {
        val fields = CommercialStrictJsonObject.parse(source, MAX_RESULT_BYTES)
        require(fields.keys == setOf("contract", "token", "authenticatedServerTimeUnixSeconds"))
        require(fields.string("contract") == CONTRACT)
        val token = fields.string("token")
        require(token.isNotEmpty() && token.toByteArray(StandardCharsets.UTF_8).size <= 4_096)
        require(token.none { it.isWhitespace() || it.isISOControl() })
        return CommercialSignedGrant(
            token = token.toByteArray(StandardCharsets.UTF_8),
            serverTimeUnixSeconds = fields.long("authenticatedServerTimeUnixSeconds"),
        )
    }

    fun encodeBase64Url(value: ByteArray): String {
        val alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
        val output = StringBuilder((value.size * 4 + 2) / 3)
        var index = 0
        while (index + 2 < value.size) {
            val first = value[index++].toInt() and 0xff
            val second = value[index++].toInt() and 0xff
            val third = value[index++].toInt() and 0xff
            output.append(alphabet[first ushr 2])
                .append(alphabet[((first and 3) shl 4) or (second ushr 4)])
                .append(alphabet[((second and 15) shl 2) or (third ushr 6)])
                .append(alphabet[third and 63])
        }
        val remaining = value.size - index
        if (remaining == 1) {
            val first = value[index].toInt() and 0xff
            output.append(alphabet[first ushr 2]).append(alphabet[(first and 3) shl 4])
        } else if (remaining == 2) {
            val first = value[index++].toInt() and 0xff
            val second = value[index].toInt() and 0xff
            output.append(alphabet[first ushr 2])
                .append(alphabet[((first and 3) shl 4) or (second ushr 4)])
                .append(alphabet[(second and 15) shl 2])
        }
        return output.toString()
    }

    fun decodeBase64Url(value: String, maximumBytes: Int, exact: Boolean = false): ByteArray {
        require(value.isNotEmpty() && value.length <= maximumBytes * 2 && value.none { it == '=' })
        require(value.all { it in BASE64_URL_ALPHABET })
        require(value.length % 4 != 1)
        val bytes = ByteArray(value.length * 3 / 4)
        var accumulator = 0
        var bits = 0
        var output = 0
        value.forEach { char ->
            accumulator = (accumulator shl 6) or BASE64_URL_ALPHABET.indexOf(char)
            bits += 6
            if (bits >= 8) {
                bits -= 8
                bytes[output++] = (accumulator ushr bits).toByte()
            }
        }
        require(bits == 0 || (bits == 2 || bits == 4) && (accumulator and ((1 shl bits) - 1)) == 0)
        val result = bytes.copyOf(output)
        require(!exact || result.size == maximumBytes)
        require(encodeBase64Url(result) == value)
        return result
    }

    private const val MAX_CHALLENGE_BYTES = 4_096
    private const val MAX_RESULT_BYTES = 8_192
    private const val BASE64_URL_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
}
