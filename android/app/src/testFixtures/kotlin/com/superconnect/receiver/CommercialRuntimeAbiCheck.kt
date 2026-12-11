package com.superconnect.receiver

private fun response(status: Int, payload: String? = null): ByteArray {
    val body = payload?.toByteArray() ?: ByteArray(0)
    return ByteArray(4 + body.size).also { value ->
        value[0] = (status ushr 24).toByte()
        value[1] = (status ushr 16).toByte()
        value[2] = (status ushr 8).toByte()
        value[3] = status.toByte()
        body.copyInto(value, 4)
        body.fill(0)
    }
}

fun main() {
    val okBytes = response(CommercialRuntimeAbi.STATUS_OK, "{\"ok\":true}")
    val ok = CommercialRuntimeAbi.decodePerformResponse(okBytes)
    check(ok == CommercialRuntimeAbi.PerformResult(
        CommercialRuntimeAbi.STATUS_OK,
        "{\"ok\":true}",
    ))
    check(okBytes.all { it == 0.toByte() })

    val rejectedBytes = response(CommercialRuntimeAbi.STATUS_TRANSPORT_REJECTED)
    check(CommercialRuntimeAbi.decodePerformResponse(rejectedBytes) ==
        CommercialRuntimeAbi.PerformResult(CommercialRuntimeAbi.STATUS_TRANSPORT_REJECTED, null))
    check(rejectedBytes.all { it == 0.toByte() })

    val unavailableBytes = response(CommercialRuntimeAbi.STATUS_TRANSPORT_UNAVAILABLE)
    check(CommercialRuntimeAbi.decodePerformResponse(unavailableBytes) ==
        CommercialRuntimeAbi.PerformResult(CommercialRuntimeAbi.STATUS_TRANSPORT_UNAVAILABLE, null))
    check(unavailableBytes.all { it == 0.toByte() })

    check(CommercialRuntimeAbi.decodePerformResponse(byteArrayOf(0, 0, 0)) == null)
    check(CommercialRuntimeAbi.decodePerformResponse(
        response(CommercialRuntimeAbi.STATUS_TRANSPORT_REJECTED, "unexpected"),
    ) == null)
    check(CommercialRuntimeAbi.decodePerformResponse(response(99)) == null)
    println("android commercial runtime ABI status envelope checks ok")
}
