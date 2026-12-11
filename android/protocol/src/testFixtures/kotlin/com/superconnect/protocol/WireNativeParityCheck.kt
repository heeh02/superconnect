package com.superconnect.protocol

import java.nio.ByteBuffer

private fun requireBytes(expected: ByteArray, actual: ByteArray, label: String) {
    check(expected.contentEquals(actual)) { "$label mismatch" }
}

private fun unhex(value: String) = ByteArray(value.length / 2) { offset ->
    value.substring(offset * 2, offset * 2 + 2).toInt(16).toByte()
}

private fun bufferWithGuard(bytes: ByteArray): ByteBuffer = ByteBuffer.allocateDirect(bytes.size + 4).apply {
    put(0x55); put(0x66); put(bytes); put(0x77); put(0x44); flip()
}

private fun frameParityAndLifecycle() {
    val payload = byteArrayOf(0x68, 0x69)
    val guarded = bufferWithGuard(payload)
    requireBytes(
        byteArrayOf(2, 1, 2, 0, 0, 0, 0x68, 0x69),
        WireNative.nativeEncodeFrame(2, 1, guarded, 2, payload.size),
        "offset frame encode",
    )
    try {
        WireNative.nativeEncodeFrame(2, 1, guarded, 2, guarded.capacity())
        error("oversized direct range accepted")
    } catch (_: IllegalArgumentException) {}

    val handle = WireNative.nativeDecoderNew()
    check(handle != 0L)
    try {
        val full = byteArrayOf(0, 0, 2, 0, 0, 0, 0x68, 0x69)
        for (byte in full.dropLast(1)) {
            check(WireNative.nativeDecoderPush(handle, bufferWithGuard(byteArrayOf(byte)), 2, 1).isEmpty())
        }
        val decoded = WireNative.nativeDecoderPush(
            handle, bufferWithGuard(byteArrayOf(full.last())), 2, 1,
        )
        requireBytes(byteArrayOf(0, 0, 0x68, 0x69), decoded.single(), "fragmented frame")

        val oversize = byteArrayOf(0, 0, 1, 0, 0, 1)
        try {
            WireNative.nativeDecoderPush(handle, bufferWithGuard(oversize), 2, oversize.size)
            error("oversize frame accepted")
        } catch (_: IllegalArgumentException) {}
        try {
            WireNative.nativeDecoderPush(handle, bufferWithGuard(byteArrayOf(0)), 2, 1)
            error("poisoned decoder accepted input")
        } catch (_: IllegalStateException) {}
        WireNative.nativeDecoderReset(handle)
        check(WireNative.nativeDecoderPush(
            handle, bufferWithGuard(byteArrayOf(0, 0, 0, 0, 0, 0)), 2, 6,
        ).size == 1)
        val pair = WireNative.nativeDecoderPush(handle, bufferWithGuard(full +
            byteArrayOf(2, 1, 0, 0, 0, 0)), 2, full.size + 6)
        check(pair.size == 2)
        requireBytes(byteArrayOf(0, 0, 0x68, 0x69), pair[0], "coalesced first frame")
        requireBytes(byteArrayOf(2, 1), pair[1], "coalesced empty frame")
    } finally {
        WireNative.nativeDecoderFree(handle)
    }
}

private fun scopedDirectAndNativeRecordCopiesAreOverwritten() {
    val secret = ByteArray(16 * 1024 + 3) { index -> (index * 17 + 3).toByte() }
    var escaped: ByteBuffer? = null
    val result = WireNative.withDirect(secret) { direct ->
        check(direct.position() == 0 && direct.limit() == secret.size &&
            direct.capacity() == secret.size) { "scoped direct range changed before JNI" }
        val observed = ByteArray(secret.size)
        direct.duplicate().get(observed)
        check(observed.contentEquals(secret))
        observed.fill(0)
        escaped = direct
        73
    }
    check(result == 73)
    val released = checkNotNull(escaped)
    check(released.position() == 0 && released.limit() == released.capacity()) {
        "released direct buffer was not restored to its full range"
    }
    val releasedBytes = ByteArray(released.capacity())
    released.duplicate().get(releasedBytes)
    check(releasedBytes.all { it == 0.toByte() }) { "direct JNI copy retained plaintext" }

    var exceptional: ByteBuffer? = null
    var exceptionalReturn = false
    try {
        WireNative.withDirect(secret) { direct ->
            exceptional = direct
            direct.position(direct.limit())
            throw AssertionError("synthetic JNI failure")
        }
        exceptionalReturn = true
    } catch (_: AssertionError) {}
    check(!exceptionalReturn) { "scoped direct exception was swallowed" }
    val exceptionalBytes = ByteArray(checkNotNull(exceptional).capacity())
    checkNotNull(exceptional).duplicate().get(exceptionalBytes)
    check(exceptionalBytes.all { it == 0.toByte() }) { "exceptional JNI copy retained plaintext" }

    val successfulRecords = arrayOf(
        byteArrayOf(0, 0, 9, 8, 7),
        byteArrayOf(2, 1, 6, 5),
    )
    val frames = framesFromNativeRecords(successfulRecords)
    check(frames.size == 2 && frames[0].payload.contentEquals(byteArrayOf(9, 8, 7)))
    check(successfulRecords.all { record -> record.all { it == 0.toByte() } }) {
        "successful JNI frame records retained payload copies"
    }

    val malformedRecords = arrayOf(
        byteArrayOf(0, 0, 0x55, 0x66),
        byteArrayOf(0),
        byteArrayOf(2, 1, 4, 3, 2, 1),
    )
    try {
        framesFromNativeRecords(malformedRecords)
        error("malformed native frame record accepted")
    } catch (_: IllegalStateException) {}
    check(malformedRecords.all { record -> record.all { it == 0.toByte() } }) {
        "valid, malformed, or unvisited JNI records survived a multi-record decode failure"
    }
    secret.fill(0)
    releasedBytes.fill(0)
    exceptionalBytes.fill(0)
    frames.forEach { it.payload.fill(0) }
}

private fun inputParity() {
    val event = InputEvent(
        type = 7, tool = 3, buttons = 2, flags = 1, timestampMs = 0x0102030405060708,
        x = Float.fromBits(0x3f800001), y = -2.5f, pressure = 0.5f,
        tiltX = -0.25f, tiltY = 0.125f, scrollX = 1.5f, scrollY = -3f,
        keyCode = 65535, pointerId = 7,
    )
    val native = InputCodec.encode(event)
    requireBytes(unhex("0703020108070605040302010100803f000020c00000003f" +
        "000080be0000003e0000c03f000040c0ffff0700"), native, "input encode")
    check(InputCodec.decode(native) == event)
    check(InputCodec.decode(native.copyOf(43)) == null)
    val invalid = native.copyOf().apply { this[0] = 8 }
    check(InputCodec.decode(invalid) == null)
}

private fun videoMetaParity() {
    val fields = VideoMetaFields(
        wireVersion = 2, isSynthetic = true, isKeyframe = true,
        sourceFrameId = 9, captureTimeMs = 10, accessUnitSeq = 11,
        streamEpoch = 0x0102030405060708,
    )
    val encoded = VideoFrameMeta.encode(fields)
    check(encoded.size == 24)
    requireBytes(unhex("534d02030807060504030201090000000a0000000b000000"),
        encoded, "video meta encode")
    val parsed = VideoFrameMeta.parse(encoded + byteArrayOf(0, 0, 0, 1))
    check(parsed?.fields == fields)
    requireBytes(byteArrayOf(0, 0, 0, 1), parsed.payload, "video payload offset")
    check(VideoFrameMeta.parse(byteArrayOf(0, 0, 0, 1)) == null)
    check(VideoFrameMeta.hasMagic(byteArrayOf(0x53, 0x4d, 9)))
    check(VideoFrameMeta.parse(byteArrayOf(0x53, 0x4d, 9)) == null)
}

fun main() {
    check(WireNative.nativeAbiVersion() == 1)
    frameParityAndLifecycle()
    scopedDirectAndNativeRecordCopiesAreOverwritten()
    inputParity()
    videoMetaParity()
    println("Android active JNI wire parity: frame/input/video-meta passed")
}
