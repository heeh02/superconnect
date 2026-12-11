package com.superconnect.receiver

import java.nio.charset.StandardCharsets

/** Strict JWT header routing before the canonical Rust SC-LICENSE verifier is called. */
internal object CommercialGrantToken {
    private const val MAX_TOKEN_BYTES = 4_096
    private const val MAX_HEADER_BYTES = 512

    /** Accept only the caller's trusted signing key id; the pinned public key is selected separately. */
    fun hasPinnedKeyId(
        token: ByteArray,
        expectedKeyId: String = CommercialProductionAuthority.LICENSE_KEY_ID,
    ): Boolean = runCatching {
        if (!commercialValidOpaque(expectedKeyId, 128)) return@runCatching false
        if (token.isEmpty() || token.size > MAX_TOKEN_BYTES) {
            false
        } else {
            val compact = token.toString(StandardCharsets.UTF_8)
            if (!compact.toByteArray(StandardCharsets.UTF_8).contentEquals(token)) {
                false
            } else {
                val segments = compact.split('.', limit = 4)
                require(segments.size == 3 && segments.all { it.isNotEmpty() && '=' !in it })
                val headerBytes = CommercialLicenseServiceWire.decodeBase64Url(
                    segments[0], MAX_HEADER_BYTES,
                )
                try {
                    val headerText = headerBytes.toString(StandardCharsets.UTF_8)
                    require(headerText.toByteArray(StandardCharsets.UTF_8).contentEquals(headerBytes))
                    val fields = CommercialStrictJsonObject.parse(headerText, MAX_HEADER_BYTES)
                    fields.keys == setOf("alg", "typ", "kid") &&
                        fields.string("alg") == "ES256" &&
                        fields.string("typ") == "SC-LICENSE-v1" &&
                        fields.string("kid") == expectedKeyId
                } finally {
                    headerBytes.fill(0)
                }
            }
        }
    }.getOrDefault(false)
}
