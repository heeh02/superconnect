package com.superconnect.receiver

import java.net.InetSocketAddress
import java.net.Socket
import java.security.MessageDigest

/** Direction-neutral identity for the two live endpoints of one TCP socket. */
internal fun Socket.connectionBindingSha256(): String? = runCatching {
    if (!isConnected || isClosed) return@runCatching null
    val local = localSocketAddress as? InetSocketAddress ?: return@runCatching null
    val remote = remoteSocketAddress as? InetSocketAddress ?: return@runCatching null
    val endpoints = listOf(local, remote).map { endpoint ->
        val address = endpoint.address?.hostAddress ?: return@runCatching null
        if (endpoint.port !in 1..65_535) return@runCatching null
        "$address\u0000${endpoint.port}"
    }.sorted()
    val canonical = endpoints.joinToString("\u0000")
    MessageDigest.getInstance("SHA-256").digest(canonical.toByteArray(Charsets.UTF_8))
        .joinToString("") { "%02x".format(it) }
}.getOrNull()
