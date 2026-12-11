package com.superconnect.receiver

private fun annexB(vararg nals: ByteArray): ByteArray = nals.fold(ByteArray(0)) { bytes, nal ->
    bytes + byteArrayOf(0, 0, 0, 1) + nal
}

private fun avcc(vararg nals: ByteArray): ByteArray = nals.fold(ByteArray(0)) { bytes, nal ->
    val length = nal.size
    bytes + byteArrayOf(
        (length ushr 24).toByte(), (length ushr 16).toByte(),
        (length ushr 8).toByte(), length.toByte(),
    ) + nal
}

fun main() {
    val parser = StandardH264AccessUnitParser()
    val sps = byteArrayOf(0x67, 0x42, 0x00, 0x1f)
    val pps = byteArrayOf(0x68, 0x0c, 0x01)
    val configInput = annexB(sps, pps)
    check(parser.consume(configInput, codecConfig = true, codecKeyframe = false) == null)
    check(configInput.all { it == 0.toByte() }) { "parser retained raw codec configuration" }

    val idr = byteArrayOf(0x65, 0x11, 0x22)
    val idrInput = avcc(idr)
    val anchor = checkNotNull(parser.consume(idrInput, codecConfig = false, codecKeyframe = true))
    check(idrInput.all { it == 0.toByte() }) { "parser retained raw IDR input" }
    check(anchor.isKeyframe)
    check(anchor.bytes.contentEquals(annexB(sps, pps, idr)))

    val delta = byteArrayOf(0x41, 0x33)
    val deltaInput = annexB(delta)
    val regular = checkNotNull(parser.consume(deltaInput, false, false))
    check(deltaInput.all { it == 0.toByte() }) { "parser retained raw delta input" }
    check(!regular.isKeyframe)
    check(regular.bytes.contentEquals(annexB(delta)))

    check(runCatching { parser.consume(avcc(byteArrayOf(0x41)), false, true) }.isFailure)
    check(runCatching { parser.consume(avcc(idr), false, false) }.isFailure)
    check(runCatching { parser.consume(annexB(sps, pps), true, true) }.isFailure)
    val malformedRaw = byteArrayOf(0, 0, 0, 4, 0x65)
    check(runCatching { parser.consume(malformedRaw, false, true) }.isFailure)
    check(malformedRaw.all { it == 0.toByte() }) { "parser error retained partial raw input" }
    check(runCatching { StandardH264AccessUnitParser().consume(avcc(idr), false, true) }.isFailure)
    check(runCatching {
        StandardEncoderOutputContract.requireReadable(1, bufferAvailable = false, partial = false)
    }.isFailure)
    check(runCatching {
        StandardEncoderOutputContract.requireReadable(1, bufferAvailable = true, partial = true)
    }.isFailure)
    check(runCatching {
        StandardEncoderOutputContract.requireReadable(
            StandardEncoderOutputContract.MAX_ACCESS_UNIT_BYTES + 1,
            bufferAvailable = true,
            partial = false,
        )
    }.isFailure)
    val rejected = StandardEncodedAccessUnit(ByteArray(32) { 0x41 }, false)
    check(!deliverStandardEncodedAccessUnit(rejected) { false } && rejected.isReleased &&
        rejected.bytes.all { it == 0.toByte() }) {
        "false AU transfer retained normalized output"
    }
    val exceptional = StandardEncodedAccessUnit(ByteArray(32) { 0x42 }, false)
    check(runCatching {
        deliverStandardEncodedAccessUnit(exceptional) { error("synthetic route failure") }
    }.isFailure && exceptional.isReleased && exceptional.bytes.all { it == 0.toByte() }) {
        "throwing AU transfer retained normalized output"
    }
    check(anchor.release() && regular.release())
    parser.close(); parser.close()
    println("ok: H264 output is normalized all-or-nothing and config-only buffers are withheld")
    println("ok: every emitted IDR carries inline SPS/PPS and codec/keyframe mismatches fail closed")
}
