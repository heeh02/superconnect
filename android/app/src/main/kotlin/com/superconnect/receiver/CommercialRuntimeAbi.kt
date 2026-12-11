package com.superconnect.receiver

/** Exact numeric contract consumed from commercial_sdk.h without loading the JNI library. */
internal object CommercialRuntimeAbi {
    const val VERSION = 1

    const val STATUS_OK = 0
    const val STATUS_INVALID_ARGUMENT = 1
    const val STATUS_BUSY = 2
    const val STATUS_TRANSPORT_REJECTED = 3
    const val STATUS_TRANSPORT_UNAVAILABLE = 4
    const val STATUS_PROTOCOL_ERROR = 5
    const val STATUS_INTERNAL_ERROR = 6

    const val COMMAND_ENSURE_ACCESS = 1
    const val COMMAND_MANAGE_ACCOUNT = 2
    const val COMMAND_RESTORE_ACCESS = 3
    const val COMMAND_SIGN_OUT = 4

    private const val HEADER_BYTES = 4
    private const val MAX_OUTCOME_BYTES = 64 * 1024

    data class PerformResult(val status: Int, val outcomeJson: String?)

    /** Decodes and wipes the JNI-owned status envelope on every path. */
    fun decodePerformResponse(response: ByteArray?): PerformResult? {
        if (response == null) return null
        return try {
            if (response.size !in HEADER_BYTES..(HEADER_BYTES + MAX_OUTCOME_BYTES)) return null
            val status = ((response[0].toInt() and 0xff) shl 24) or
                ((response[1].toInt() and 0xff) shl 16) or
                ((response[2].toInt() and 0xff) shl 8) or
                (response[3].toInt() and 0xff)
            if (status !in STATUS_OK..STATUS_INTERNAL_ERROR) return null
            val payload = if (response.size == HEADER_BYTES) null else {
                response.copyOfRange(HEADER_BYTES, response.size).toString(Charsets.UTF_8)
                    .takeIf { it.isNotBlank() && it.toByteArray(Charsets.UTF_8).size <= MAX_OUTCOME_BYTES }
                    ?: return null
            }
            if (status == STATUS_OK && payload == null || status != STATUS_OK && payload != null) return null
            PerformResult(status, payload)
        } finally {
            response.fill(0)
        }
    }
}
