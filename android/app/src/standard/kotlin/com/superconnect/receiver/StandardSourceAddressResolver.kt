package com.superconnect.receiver

import android.net.DnsResolver
import android.net.Network
import android.os.Build
import android.os.CancellationSignal
import java.net.InetAddress
import java.util.concurrent.TimeUnit

internal interface StandardSourceAddressResolution {
    fun cancel()
    fun drain(timeoutMs: Long): Boolean
}

internal interface StandardSourceAddressResolver {
    fun resolve(
        endpoint: StandardSourceEndpoint,
        complete: (Result<List<InetAddress>>) -> Unit,
    ): StandardSourceAddressResolution
}

internal class AndroidStandardSourceAddressResolver(
    private val network: Network,
) : StandardSourceAddressResolver {
    private val selected = StandardSourceNetworkAddressResolver(
        sdkInt = Build.VERSION.SDK_INT,
        modern = object : StandardSourceAddressResolver {
            override fun resolve(
                endpoint: StandardSourceEndpoint,
                complete: (Result<List<InetAddress>>) -> Unit,
            ) = resolveModern(endpoint, complete)
        },
        legacy = BlockingStandardSourceAddressResolver { endpoint ->
            network.getAllByName(endpoint.host).toList()
        },
    )

    override fun resolve(
        endpoint: StandardSourceEndpoint,
        complete: (Result<List<InetAddress>>) -> Unit,
    ): StandardSourceAddressResolution = selected.resolve(endpoint, complete)

    private fun resolveModern(
        endpoint: StandardSourceEndpoint,
        complete: (Result<List<InetAddress>>) -> Unit,
    ): StandardSourceAddressResolution {
        val cancellation = CancellationSignal()
        val once = java.util.concurrent.atomic.AtomicBoolean(false)
        val completed = java.util.concurrent.CountDownLatch(1)
        val deliver: (Result<List<InetAddress>>) -> Unit = { value ->
            if (once.compareAndSet(false, true)) {
                try { complete(value) } finally { completed.countDown() }
            }
        }
        runCatching {
            DnsResolver.getInstance().query(
                network,
                endpoint.host,
                DnsResolver.FLAG_EMPTY,
                DIRECT_EXECUTOR,
                cancellation,
                object : DnsResolver.Callback<List<InetAddress>> {
                    override fun onAnswer(answer: List<InetAddress>, rcode: Int) =
                        deliver(Result.success(answer))
                    override fun onError(error: DnsResolver.DnsException) =
                        deliver(Result.failure(error))
                },
            )
        }.onFailure { deliver(Result.failure(it)) }
        return object : StandardSourceAddressResolution {
            override fun cancel() {
                cancellation.cancel()
                deliver(Result.failure(InterruptedException("DNS cancelled")))
            }
            override fun drain(timeoutMs: Long): Boolean =
                completed.await(timeoutMs, TimeUnit.MILLISECONDS)
        }
    }

    private companion object { val DIRECT_EXECUTOR = java.util.concurrent.Executor(Runnable::run) }
}

internal class StandardSourceNetworkAddressResolver(
    private val sdkInt: Int,
    private val modern: StandardSourceAddressResolver,
    private val legacy: StandardSourceAddressResolver,
) : StandardSourceAddressResolver {
    override fun resolve(
        endpoint: StandardSourceEndpoint,
        complete: (Result<List<InetAddress>>) -> Unit,
    ): StandardSourceAddressResolution {
        standardSourceLiteralAddress(endpoint.host)?.let { address ->
            return LiteralStandardSourceAddressResolver(listOf(address)).resolve(endpoint, complete)
        }
        return (if (sdkInt >= 29) modern else legacy).resolve(endpoint, complete)
    }
}

/** Strict numeric parser: no hostname lookup, no scoped IPv6 ambiguity, direct getByAddress only. */
internal fun standardSourceLiteralAddress(source: String): InetAddress? {
    val host = when {
        source.startsWith("[") && source.endsWith("]") -> source.substring(1, source.length - 1)
        '[' in source || ']' in source -> return null
        else -> source
    }
    if ('%' in host) return null
    parseIpv4(host)?.let { return InetAddress.getByAddress(it) }
    if (':' !in host) return null
    val firstGap = host.indexOf("::")
    if (firstGap >= 0 && host.indexOf("::", firstGap + 2) >= 0) return null
    val leftSource = if (firstGap >= 0) host.substring(0, firstGap) else host
    val rightSource = if (firstGap >= 0) host.substring(firstGap + 2) else ""
    fun words(value: String, allowIpv4: Boolean): List<Int>? {
        if (value.isEmpty()) return emptyList()
        val fields = value.split(':')
        val answer = mutableListOf<Int>()
        fields.forEachIndexed { index, field ->
            if (field.isEmpty()) return null
            if ('.' in field) {
                if (!allowIpv4 || index != fields.lastIndex) return null
                val ipv4 = parseIpv4(field) ?: return null
                answer += ((ipv4[0].toInt() and 0xff) shl 8) or
                    (ipv4[1].toInt() and 0xff)
                answer += ((ipv4[2].toInt() and 0xff) shl 8) or
                    (ipv4[3].toInt() and 0xff)
            } else {
                if (field.length !in 1..4 || field.any { it.digitToIntOrNull(16) == null }) {
                    return null
                }
                answer += field.toInt(16)
            }
        }
        return answer
    }
    val left = words(leftSource, firstGap < 0) ?: return null
    val right = words(rightSource, true) ?: return null
    val gap = 8 - left.size - right.size
    if ((firstGap < 0 && gap != 0) || (firstGap >= 0 && gap < 1)) return null
    val all = left + List(gap) { 0 } + right
    if (all.size != 8) return null
    val bytes = ByteArray(16)
    all.forEachIndexed { index, value ->
        bytes[index * 2] = (value ushr 8).toByte()
        bytes[index * 2 + 1] = value.toByte()
    }
    return InetAddress.getByAddress(bytes)
}

/** Loopback classification never performs process-global DNS before a route is captured. */
internal fun standardSourceLoopbackAddresses(host: String): List<InetAddress>? {
    if (host.equals("localhost", ignoreCase = true)) return listOf(
        InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1)),
        InetAddress.getByAddress(ByteArray(15) + byteArrayOf(1)),
    )
    val literal = standardSourceLiteralAddress(host) ?: return null
    return listOf(literal).takeIf { literal.isLoopbackAddress }
}

private fun parseIpv4(source: String): ByteArray? {
    val fields = source.split('.')
    if (fields.size != 4) return null
    val values = fields.map { field ->
        if (field.isEmpty() || field.any { !it.isDigit() }) return null
        field.toIntOrNull()?.takeIf { it in 0..255 } ?: return null
    }
    return ByteArray(4) { values[it].toByte() }
}

internal class BlockingStandardSourceAddressResolver(
    private val resolve: (StandardSourceEndpoint) -> List<InetAddress>,
) : StandardSourceAddressResolver {
    override fun resolve(endpoint: StandardSourceEndpoint,
        complete: (Result<List<InetAddress>>) -> Unit): StandardSourceAddressResolution {
        val worker = Thread({ complete(runCatching { resolve(endpoint) }) },
            "sc-standard-source-resolver")
        worker.isDaemon = true
        worker.start()
        return object : StandardSourceAddressResolution {
            override fun cancel() = worker.interrupt()
            override fun drain(timeoutMs: Long): Boolean {
                if (worker === Thread.currentThread()) return false
                if (timeoutMs <= 0) return !worker.isAlive
                worker.join(timeoutMs)
                return !worker.isAlive
            }
        }
    }
}

internal class LiteralStandardSourceAddressResolver(
    private val addresses: List<InetAddress>,
) : StandardSourceAddressResolver {
    override fun resolve(endpoint: StandardSourceEndpoint,
        complete: (Result<List<InetAddress>>) -> Unit): StandardSourceAddressResolution {
        complete(Result.success(addresses))
        return object : StandardSourceAddressResolution {
            override fun cancel() = Unit
            override fun drain(timeoutMs: Long) = true
        }
    }
}
