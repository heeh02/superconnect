package com.superconnect.receiver

/** Validates the user-entered target without letting UI copy decide endpoint semantics. */
internal fun standardSourceEndpointFromInput(host: String, port: Int): StandardSourceEndpoint? {
    val normalized = host.trim()
    if (normalized.any(Char::isWhitespace)) return null
    if ((':' in normalized || '[' in normalized || ']' in normalized) &&
        standardSourceLiteralAddress(normalized) == null) return null
    return runCatching { StandardSourceEndpoint(normalized, port) }.getOrNull()
}
