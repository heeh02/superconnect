package com.superconnect.receiver

import java.nio.charset.StandardCharsets

/** The account DTOs are an application-service contract, never a casting-protocol message. */
internal object CommercialEmailActivationContract {
    const val ID = "SC-EMAIL-ACTIVATION-v1"
    const val MAX_BODY_BYTES = 1_024
    const val MAX_EMAIL_BYTES = 254
    const val MAX_OPAQUE_BYTES = 128
    const val MAX_REQUEST_ID_BYTES = 64
    const val CODE_LENGTH = 6
    const val CODE_LIFETIME_SECONDS = 600L
    const val SESSION_LIFETIME_SECONDS = 900L
}

internal data class CommercialEmailCodeRequest(val email: String) {
    init { require(validEmail(email)) { "invalid email address" } }

    fun toJson(): String = "{\"email\":${commercialJsonString(email)}}"

    companion object {
        fun fromJson(source: String): CommercialEmailCodeRequest? = runCatching {
            val fields = CommercialStrictJsonObject.parse(source, CommercialEmailActivationContract.MAX_BODY_BYTES)
            require(fields.keys == setOf("email"))
            CommercialEmailCodeRequest(fields.string("email"))
        }.getOrNull()
    }
}

internal data class CommercialEmailCodeResponse(
    val contract: String,
    val requestId: String,
    val expiresAtUnixSeconds: Long,
    val resendAfterUnixSeconds: Long,
) {
    init {
        require(contract == CommercialEmailActivationContract.ID)
        require(validRequestId(requestId))
        require(expiresAtUnixSeconds > 0)
        require(resendAfterUnixSeconds > 0 && resendAfterUnixSeconds <= expiresAtUnixSeconds)
    }

    companion object {
        fun fromJson(source: String): CommercialEmailCodeResponse? = runCatching {
            val fields = CommercialStrictJsonObject.parse(source, CommercialEmailActivationContract.MAX_BODY_BYTES)
            require(fields.keys == setOf(
                "contract", "requestId", "expiresAtUnixSeconds", "resendAfterUnixSeconds",
            ))
            CommercialEmailCodeResponse(
                fields.string("contract"), fields.string("requestId"),
                fields.long("expiresAtUnixSeconds"), fields.long("resendAfterUnixSeconds"),
            )
        }.getOrNull()
    }
}

internal data class CommercialEmailSessionRequest(
    val requestId: String,
    val code: String,
) {
    init {
        require(validRequestId(requestId))
        require(code.length == CommercialEmailActivationContract.CODE_LENGTH && code.all { it in '0'..'9' })
    }

    fun toJson(): String = "{\"requestId\":${commercialJsonString(requestId)},\"code\":${commercialJsonString(code)}}"

    companion object {
        fun fromJson(source: String): CommercialEmailSessionRequest? = runCatching {
            val fields = CommercialStrictJsonObject.parse(source, CommercialEmailActivationContract.MAX_BODY_BYTES)
            require(fields.keys == setOf("requestId", "code"))
            CommercialEmailSessionRequest(fields.string("requestId"), fields.string("code"))
        }.getOrNull()
    }
}

internal data class CommercialEmailSessionResponse(
    val contract: String,
    val sessionToken: String,
    val expiresAtUnixSeconds: Long,
) {
    init {
        require(contract == CommercialEmailActivationContract.ID)
        require(validOpaque(sessionToken, maxBytes = 2_048))
        require(expiresAtUnixSeconds > 0)
    }

    companion object {
        fun fromJson(source: String): CommercialEmailSessionResponse? = runCatching {
            val fields = CommercialStrictJsonObject.parse(source, CommercialEmailActivationContract.MAX_BODY_BYTES)
            require(fields.keys == setOf("contract", "sessionToken", "expiresAtUnixSeconds"))
            CommercialEmailSessionResponse(
                fields.string("contract"), fields.string("sessionToken"),
                fields.long("expiresAtUnixSeconds"),
            )
        }.getOrNull()
    }
}

internal data class CommercialAccountSession(
    val token: String,
    val expiresAtUnixSeconds: Long,
) {
    init {
        require(validOpaque(token, maxBytes = 2_048))
        require(expiresAtUnixSeconds > 0)
    }
}

internal enum class CommercialDeviceOperation(val wireValue: String, val proofValue: Int) {
    ENROLL("enroll", 1),
    REFRESH("refresh", 2),
}

internal data class CommercialDeviceChallenge(
    val operation: CommercialDeviceOperation,
    val audience: String,
    val challengeId: String,
    val nonce: ByteArray,
    val expiresAtUnixSeconds: Long,
    val serverTimeUnixSeconds: Long,
) {
    init {
        require(audience.isNotBlank() && validOpaque(audience))
        require(validOpaque(challengeId))
        require(nonce.size == 32 && nonce.any { it != 0.toByte() })
        require(expiresAtUnixSeconds > serverTimeUnixSeconds)
        require(expiresAtUnixSeconds - serverTimeUnixSeconds <= 300)
    }
}

internal data class CommercialDeviceEnrollment(
    val thumbprint: ByteArray,
    val changed: Boolean,
    val serverTimeUnixSeconds: Long,
) {
    init { require(thumbprint.size == 32 && thumbprint.any { it != 0.toByte() }); require(serverTimeUnixSeconds > 0) }
}

internal data class CommercialPaymentVerification(
    val verified: Boolean,
    val changed: Boolean,
    val serverTimeUnixSeconds: Long,
) {
    init { require(serverTimeUnixSeconds > 0) }
}

internal sealed interface CommercialProviderReference {
    data class AppGallery(
        val purchaseOrderId: String,
        val purchaseToken: String,
        val productId: String,
    ) : CommercialProviderReference {
        init {
            require(validOpaque(purchaseOrderId, 256))
            require(validOpaque(purchaseToken, 256))
            require(validOpaque(productId))
        }
    }

    data class ApprovedDirectCheckout(val checkoutSessionId: String) : CommercialProviderReference {
        init { require(validOpaque(checkoutSessionId)) }
    }
}

/** A token is still opaque until the Rust verifier accepts it for this device. */
internal data class CommercialSignedGrant(
    val token: ByteArray,
    val serverTimeUnixSeconds: Long,
) {
    init { require(token.isNotEmpty() && token.size <= 4_096); require(serverTimeUnixSeconds > 0) }
}

private fun validEmail(value: String): Boolean {
    val bytes = value.toByteArray(StandardCharsets.UTF_8)
    if (bytes.isEmpty() || bytes.size > CommercialEmailActivationContract.MAX_EMAIL_BYTES) return false
    if (!value.all { it.code in 0..0x7f } || value.any { it.isISOControl() || it.isWhitespace() }) return false
    val parts = value.split('@')
    if (parts.size != 2) return false
    val local = parts[0]
    val domain = parts[1]
    if (local.isEmpty() || local.length > 64 || local.startsWith('.') || local.endsWith('.') ||
        local.contains("..") || !local.all { it.isLetterOrDigit() || it in ".!#$%&'*+-/=?^_`{|}~" }) {
        return false
    }
    val labels = domain.split('.')
    return labels.size >= 2 && labels.all { label ->
        label.isNotEmpty() && label.length <= 63 && !label.startsWith('-') && !label.endsWith('-') &&
            label.all { it.isLetterOrDigit() || it == '-' }
    }
}

internal fun commercialValidOpaque(
    value: String,
    maxBytes: Int = CommercialEmailActivationContract.MAX_OPAQUE_BYTES,
): Boolean {
    val bytes = value.toByteArray(StandardCharsets.UTF_8)
    return bytes.isNotEmpty() && bytes.size <= maxBytes &&
        value.none { it.isISOControl() || it.isWhitespace() }
}

private fun validOpaque(value: String, maxBytes: Int = CommercialEmailActivationContract.MAX_OPAQUE_BYTES) =
    commercialValidOpaque(value, maxBytes)

private fun validRequestId(value: String): Boolean =
    value.startsWith("em_") && value.toByteArray(StandardCharsets.UTF_8).size <=
        CommercialEmailActivationContract.MAX_REQUEST_ID_BYTES &&
        value.drop(3).isNotEmpty() && value.drop(3).all {
            it.isLetterOrDigit() || it == '_' || it == '-'
        }

internal fun commercialJsonString(value: String): String = buildString(value.length + 2) {
    append('"')
    value.forEach { char ->
        when (char) {
            '\\' -> append("\\\\")
            '"' -> append("\\\"")
            '\b' -> append("\\b")
            '\u000C' -> append("\\f")
            '\n' -> append("\\n")
            '\r' -> append("\\r")
            '\t' -> append("\\t")
            in '\u0000'..'\u001f' -> append("\\u%04x".format(char.code))
            else -> append(char)
        }
    }
    append('"')
}

private sealed interface CommercialStrictJsonValue {
    data class Text(val value: String) : CommercialStrictJsonValue
    data class Integer(val value: Long) : CommercialStrictJsonValue
    data class BooleanValue(val value: Boolean) : CommercialStrictJsonValue
}

/** Small strict flat-object parser: duplicate, unknown, non-integer and trailing values fail closed. */
internal class CommercialStrictJsonObject private constructor(
    private val values: Map<String, CommercialStrictJsonValue>,
) {
    val keys: Set<String> get() = values.keys
    fun string(name: String): String = (values[name] as? CommercialStrictJsonValue.Text)?.value
        ?: error("field is not a string: $name")
    fun long(name: String): Long = (values[name] as? CommercialStrictJsonValue.Integer)?.value
        ?: error("field is not an integer: $name")
    fun boolean(name: String): Boolean = (values[name] as? CommercialStrictJsonValue.BooleanValue)?.value
        ?: error("field is not a boolean: $name")

    companion object {
        fun parse(source: String, maxBytes: Int): CommercialStrictJsonObject {
            require(source.toByteArray(StandardCharsets.UTF_8).size <= maxBytes)
            val parser = Parser(source)
            val values = parser.objectValue()
            require(parser.atEnd())
            return CommercialStrictJsonObject(values)
        }
    }

    private class Parser(private val source: String) {
        private var offset = 0

        fun atEnd(): Boolean {
            whitespace()
            return offset == source.length
        }

        fun objectValue(): Map<String, CommercialStrictJsonValue> {
            whitespace(); expect('{'); whitespace()
            val result = LinkedHashMap<String, CommercialStrictJsonValue>()
            if (take('}')) return result
            while (true) {
                val key = string()
                whitespace(); expect(':')
                require(result.put(key, value()) == null) { "duplicate JSON field" }
                whitespace()
                when {
                    take('}') -> return result
                    take(',') -> { whitespace(); require(offset < source.length) }
                    else -> error("invalid JSON object separator")
                }
            }
        }

        private fun value(): CommercialStrictJsonValue {
            whitespace(); require(offset < source.length)
            return when {
                source[offset] == '"' -> CommercialStrictJsonValue.Text(string())
                source.startsWith("true", offset) -> {
                    offset += 4; CommercialStrictJsonValue.BooleanValue(true)
                }
                source.startsWith("false", offset) -> {
                    offset += 5; CommercialStrictJsonValue.BooleanValue(false)
                }
                else -> CommercialStrictJsonValue.Integer(integer())
            }
        }

        private fun string(): String {
            expect('"')
            val result = StringBuilder()
            while (offset < source.length) {
                when (val char = source[offset++]) {
                    '"' -> return result.toString().also {
                        require(it.none { value -> value.isISOControl() })
                    }
                    '\\' -> {
                        require(offset < source.length)
                        when (val escaped = source[offset++]) {
                            '"', '\\', '/' -> result.append(escaped)
                            'b' -> result.append('\b')
                            'f' -> result.append('\u000C')
                            'n' -> result.append('\n')
                            'r' -> result.append('\r')
                            't' -> result.append('\t')
                            'u' -> {
                                require(offset + 4 <= source.length)
                                val code = source.substring(offset, offset + 4).toIntOrNull(16)
                                    ?: error("invalid unicode escape")
                                offset += 4
                                result.append(code.toChar())
                            }
                            else -> error("invalid JSON escape")
                        }
                    }
                    else -> { require(!char.isISOControl()); result.append(char) }
                }
            }
            error("unterminated JSON string")
        }

        private fun integer(): Long {
            val start = offset
            if (take('-')) require(offset < source.length)
            if (take('0')) {
                require(offset == source.length || !source[offset].isDigit())
            } else {
                require(offset < source.length && source[offset] in '1'..'9')
                while (offset < source.length && source[offset].isDigit()) offset++
            }
            return source.substring(start, offset).toLongOrNull() ?: error("invalid integer")
        }

        private fun whitespace() {
            while (offset < source.length && source[offset] in " \t\r\n") offset++
        }

        private fun expect(value: Char) { require(offset < source.length && source[offset++] == value) }
        private fun take(value: Char): Boolean =
            offset < source.length && source[offset] == value && (++offset > 0)
    }
}
