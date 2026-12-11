package com.superconnect.receiver

import java.util.concurrent.atomic.AtomicBoolean

/** One exact normalized AU owner. A true handoff transfers release responsibility downstream. */
internal class StandardEncodedAccessUnit(
    val bytes: ByteArray,
    val isKeyframe: Boolean,
    presentationTimeUs: Long = 0,
    /** Immutable codec/input-Surface generation assigned before this AU can be captured. */
    encoderGeneration: Long = 0,
) {
    private val released = AtomicBoolean(false)
    var presentationTimeUs: Long = presentationTimeUs
        private set
    var encoderGeneration: Long = encoderGeneration
        private set

    fun bind(presentationTimeUs: Long, encoderGeneration: Long): StandardEncodedAccessUnit {
        check(!released.get() && presentationTimeUs >= 0 && encoderGeneration > 0)
        this.presentationTimeUs = presentationTimeUs
        this.encoderGeneration = encoderGeneration
        return this
    }

    fun release(): Boolean {
        if (!released.compareAndSet(false, true)) return false
        bytes.fill(0)
        return true
    }

    internal val isReleased: Boolean get() = released.get()
}

/** False/throw keeps ownership at this boundary and therefore releases before returning. */
internal fun deliverStandardEncodedAccessUnit(
    unit: StandardEncodedAccessUnit,
    transfer: (StandardEncodedAccessUnit) -> Boolean,
): Boolean {
    var transferred = false
    return try {
        transferred = transfer(unit)
        transferred
    } finally {
        if (!transferred) unit.release()
    }
}

/** Strict AVCC/Annex-B normalizer. It never publishes a partial or config-only access unit. */
internal class StandardH264AccessUnitParser : AutoCloseable {
    private var sps: ByteArray? = null
    private var pps: ByteArray? = null

    fun consume(
        bytes: ByteArray,
        codecConfig: Boolean,
        codecKeyframe: Boolean,
    ): StandardEncodedAccessUnit? {
        var nals: List<ByteArray> = emptyList()
        var normalized: ByteArray? = null
        try {
            require(bytes.isNotEmpty() &&
                bytes.size <= StandardEncoderOutputContract.MAX_ACCESS_UNIT_BYTES) {
                "invalid H264 output size"
            }
            nals = parse(bytes)
            if (nals.isEmpty()) throw IllegalArgumentException("empty H264 output")
            nals.filter { type(it) == SPS }.lastOrNull()?.let(::replaceSps)
            nals.filter { type(it) == PPS }.lastOrNull()?.let(::replacePps)
            val hasIdr = nals.any { type(it) == IDR }
            val picture = nals.any { type(it) in 1..5 }
            if (codecKeyframe != hasIdr) {
                throw IllegalArgumentException("MediaCodec/H264 keyframe mismatch")
            }
            if (!picture) return null
            if (hasIdr && (sps == null || pps == null)) {
                throw IllegalArgumentException("IDR missing SPS/PPS")
            }

            val outputNals = if (hasIdr) {
                val prefix = buildList {
                    if (nals.none { type(it) == SPS }) add(checkNotNull(sps))
                    if (nals.none { type(it) == PPS }) add(checkNotNull(pps))
                }
                prefix + nals
            } else nals
            normalized = outputNals.toAnnexB()
            require(checkNotNull(normalized).size <=
                StandardEncoderOutputContract.MAX_ACCESS_UNIT_BYTES) {
                "normalized H264 access unit exceeds limit"
            }
            return StandardEncodedAccessUnit(checkNotNull(normalized), hasIdr).also {
                normalized = null
            }
        } finally {
            nals.forEach { it.fill(0) }
            normalized?.fill(0)
            bytes.fill(0)
        }
    }

    private fun parse(bytes: ByteArray): List<ByteArray> = when {
        startsWithStartCode(bytes) -> parseAnnexB(bytes)
        bytes.size >= 7 && bytes[0] == 1.toByte() -> parseAvcConfiguration(bytes)
        else -> parseAvcc(bytes)
    }

    private fun parseAnnexB(bytes: ByteArray): List<ByteArray> {
        val starts = mutableListOf<Pair<Int, Int>>()
        var index = 0
        while (index + 3 <= bytes.size) {
            val length = when {
                index + 4 <= bytes.size && bytes[index] == 0.toByte() &&
                    bytes[index + 1] == 0.toByte() && bytes[index + 2] == 0.toByte() &&
                    bytes[index + 3] == 1.toByte() -> 4
                bytes[index] == 0.toByte() && bytes[index + 1] == 0.toByte() &&
                    bytes[index + 2] == 1.toByte() -> 3
                else -> 0
            }
            if (length > 0) { starts += index to length; index += length } else index++
        }
        if (starts.isEmpty() || starts.first().first != 0) {
            throw IllegalArgumentException("malformed Annex-B output")
        }
        val output = mutableListOf<ByteArray>()
        try {
            starts.forEachIndexed { position, (start, length) ->
                val end = starts.getOrNull(position + 1)?.first ?: bytes.size
                if (start + length >= end) throw IllegalArgumentException("empty Annex-B NAL")
                output += bytes.copyOfRange(start + length, end)
            }
            return output
        } catch (error: Throwable) {
            output.forEach { it.fill(0) }
            throw error
        }
    }

    private fun parseAvcc(bytes: ByteArray): List<ByteArray> {
        val output = mutableListOf<ByteArray>()
        try {
            var offset = 0
            while (offset < bytes.size) {
                if (bytes.size - offset < 4) throw IllegalArgumentException("truncated AVCC length")
                val length = ((bytes[offset].toInt() and 0xff) shl 24) or
                    ((bytes[offset + 1].toInt() and 0xff) shl 16) or
                    ((bytes[offset + 2].toInt() and 0xff) shl 8) or
                    (bytes[offset + 3].toInt() and 0xff)
                offset += 4
                if (length <= 0 || length > bytes.size - offset) {
                    throw IllegalArgumentException("invalid AVCC NAL length")
                }
                output += bytes.copyOfRange(offset, offset + length)
                offset += length
            }
            return output
        } catch (error: Throwable) {
            output.forEach { it.fill(0) }
            throw error
        }
    }

    private fun parseAvcConfiguration(bytes: ByteArray): List<ByteArray> {
        val output = mutableListOf<ByteArray>()
        try {
            var offset = 5
            val spsCount = bytes[offset++].toInt() and 0x1f
            repeat(spsCount) { output += takeSized(bytes, offset).also { offset += it.size + 2 } }
            if (offset >= bytes.size) throw IllegalArgumentException("missing AVC PPS count")
            val ppsCount = bytes[offset++].toInt() and 0xff
            repeat(ppsCount) { output += takeSized(bytes, offset).also { offset += it.size + 2 } }
            if (offset != bytes.size) throw IllegalArgumentException("trailing AVC configuration bytes")
            return output
        } catch (error: Throwable) {
            output.forEach { it.fill(0) }
            throw error
        }
    }

    private fun takeSized(bytes: ByteArray, offset: Int): ByteArray {
        if (offset + 2 > bytes.size) throw IllegalArgumentException("truncated AVC config length")
        val length = ((bytes[offset].toInt() and 0xff) shl 8) or
            (bytes[offset + 1].toInt() and 0xff)
        if (length <= 0 || offset + 2 + length > bytes.size) {
            throw IllegalArgumentException("invalid AVC config NAL")
        }
        return bytes.copyOfRange(offset + 2, offset + 2 + length)
    }

    private fun startsWithStartCode(bytes: ByteArray): Boolean =
        bytes.size >= 3 && bytes[0] == 0.toByte() && bytes[1] == 0.toByte() &&
            (bytes[2] == 1.toByte() ||
                (bytes.size >= 4 && bytes[2] == 0.toByte() && bytes[3] == 1.toByte()))
    private fun type(nal: ByteArray): Int = nal.first().toInt() and 0x1f
    private fun List<ByteArray>.toAnnexB(): ByteArray {
        val size = sumOf { 4 + it.size }
        val result = ByteArray(size)
        var offset = 0
        for (nal in this) {
            result[offset + 3] = 1
            nal.copyInto(result, offset + 4)
            offset += 4 + nal.size
        }
        return result
    }

    private fun replaceSps(value: ByteArray) {
        val replacement = value.copyOf()
        sps?.fill(0)
        sps = replacement
    }

    private fun replacePps(value: ByteArray) {
        val replacement = value.copyOf()
        pps?.fill(0)
        pps = replacement
    }

    override fun close() {
        sps?.fill(0); sps = null
        pps?.fill(0); pps = null
    }

    private companion object { const val IDR = 5; const val SPS = 7; const val PPS = 8 }
}
