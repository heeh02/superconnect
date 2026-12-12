package com.superconnect.receiver

internal const val DEFAULT_SOURCE_PORT = 8888

internal data class StandardSourceEndpoint(val host: String, val port: Int) {
    init {
        require(host.isNotBlank() && host.length <= 253) { "invalid source target host" }
        require(port in 1..65535) { "invalid source target port" }
    }
}

internal sealed interface StandardSourceEndpointInput {
    data class Valid(val endpoint: StandardSourceEndpoint) : StandardSourceEndpointInput

    enum class Problem(val message: String, val focusPort: Boolean = false) : StandardSourceEndpointInput {
        Address("请输入有效的接收端 IP 或主机名。"),
        Dot("请用英文句点 . 分隔地址。"),
        InlinePort("地址中的端口应为 1–65535。IPv6 带端口时请使用 [地址]:端口。"),
        Port("请输入 1–65535 的端口，或留空使用默认端口。", true),
        Conflict("两个端口不一致。请清空端口栏，或填写与地址相同的端口。", true),
    }
}

/** A separate port is explicit only when entered. An unbracketed IPv6 suffix is never a port. */
internal fun parseStandardSourceEndpoint(
    address: String,
    portText: String,
): StandardSourceEndpointInput {
    val value = address.trim()
    val invalid = StandardSourceEndpointInput.Problem.Address
    if (value.isEmpty() || value.length > 259 || value.any(Char::isWhitespace)) return invalid
    if ('。' in value || '．' in value) return StandardSourceEndpointInput.Problem.Dot

    val host: String
    val suffix: String?
    when {
        value.startsWith('[') -> {
            val close = value.indexOf(']')
            if (close < 2 || (close != value.lastIndex && value[close + 1] != ':')) return invalid
            host = value.substring(1, close)
            if (':' !in host) return invalid
            suffix = if (close == value.lastIndex) null else value.substring(close + 2)
        }
        value.count { it == ':' } == 1 -> {
            host = value.substringBefore(':')
            suffix = value.substringAfter(':')
        }
        else -> {
            host = value
            suffix = null
        }
    }
    if (!validSourceHost(host)) return invalid
    val inline = suffix?.let { parseSourcePort(it) ?: return StandardSourceEndpointInput.Problem.InlinePort }
    val explicit = portText.trim().takeIf(String::isNotEmpty)?.let {
        parseSourcePort(it) ?: return StandardSourceEndpointInput.Problem.Port
    }
    if (inline != null && explicit != null && inline != explicit) {
        return StandardSourceEndpointInput.Problem.Conflict
    }
    return StandardSourceEndpointInput.Valid(StandardSourceEndpoint(host, inline ?: explicit ?: DEFAULT_SOURCE_PORT))
}

private fun parseSourcePort(value: String): Int? =
    if (value.length in 1..5 && value.all { it in '0'..'9' }) value.toInt().takeIf { it in 1..65535 }
    else null

/** Validate locally. Name resolution belongs to the network selected by the connection owner. */
private fun validSourceHost(host: String): Boolean {
    if (host.length !in 1..253 || host.any { it !in '!'..'~' || it == '[' || it == ']' }) return false
    if (':' in host) return standardSourceLiteralAddress(host) != null
    if (host.all { it in '0'..'9' || it == '.' }) {
        return standardSourceLiteralAddress(host) != null &&
            host.split('.').none { it.length > 1 && it.startsWith('0') }
    }
    return host.split('.').all { label ->
        label.length in 1..63 && label.first() != '-' && label.last() != '-' &&
            label.all { it.isLetterOrDigit() || it == '-' }
    }
}

internal fun standardSourceEndpointFromInput(host: String, port: Int): StandardSourceEndpoint? =
    (parseStandardSourceEndpoint(host, port.toString()) as? StandardSourceEndpointInput.Valid)?.endpoint

/** Hidden fields may contain a previous draft. Only connect to an explicitly displayed endpoint. */
internal fun StandardSourceWorkspaceState.parseTarget(
    editing: Boolean,
    host: String,
    port: String,
): StandardSourceEndpointInput {
    if (!connection.canSelectTarget || workspace != StandardWorkspace.Source) {
        return StandardSourceEndpointInput.Problem.Address
    }
    if (editing) return parseStandardSourceEndpoint(host, port)
    val target = selectedTarget ?: return StandardSourceEndpointInput.Problem.Address
    return parseStandardSourceEndpoint(target.host, target.port.toString())
}
