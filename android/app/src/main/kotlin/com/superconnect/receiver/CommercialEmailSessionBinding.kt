package com.superconnect.receiver

import java.nio.charset.StandardCharsets
/** Extracts an opaque AppGallery developer-payload hint; the server still authenticates the token. */
internal object CommercialEmailSessionBinding {
    fun applicationUserName(session: CommercialAccountSession): String? = runCatching {
        val segments = session.token.split('.')
        require(segments.size == 3 && segments[0] == "emailv1")
        val payloadBytes = decode(segments[1], 1_024)
        val signatureBytes = decode(segments[2], 32, 32)
        try {
            val payloadText = payloadBytes.toString(StandardCharsets.UTF_8)
            require(payloadText.toByteArray(StandardCharsets.UTF_8).contentEquals(payloadBytes))
            val payload = CommercialStrictJsonObject.parse(payloadText, 1_024)
            require(payload.keys == setOf(
                "contract", "subject", "issuedAtUnixSeconds", "expiresAtUnixSeconds",
                "nonceBase64URL",
            ))
            require(payload.string("contract") == CommercialEmailActivationContract.ID)
            val subject = payload.string("subject")
            val issuedAt = payload.long("issuedAtUnixSeconds")
            val expiresAt = payload.long("expiresAtUnixSeconds")
            require(subject.matches(Regex("email_[A-Za-z0-9_-]{43}")))
            require(issuedAt > 0 && expiresAt == session.expiresAtUnixSeconds)
            require(expiresAt - issuedAt == 900L)
            decode(payload.string("nonceBase64URL"), 16, 16).fill(0)
            subject
        } finally {
            payloadBytes.fill(0)
            signatureBytes.fill(0)
        }
    }.getOrNull()

    private fun decode(value: String, maximum: Int, exact: Int = 0): ByteArray {
        require(value.isNotEmpty() && value.length <= maximum * 2 && '=' !in value)
        require(value.all { it.isLetterOrDigit() || it == '_' || it == '-' })
        val decoded = CommercialLicenseServiceWire.decodeBase64Url(value, maximum, exact != 0)
        require(exact == 0 || decoded.size == exact)
        return decoded
    }
}
