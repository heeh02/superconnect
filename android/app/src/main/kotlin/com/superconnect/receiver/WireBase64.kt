package com.superconnect.receiver

/** Small strict RFC 4648 codec so session wire tests use the same bytes on Android and the host JVM. */
internal object WireBase64 {
    private const val ALPHABET =
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

    fun encode(value: ByteArray): String {
        if (value.isEmpty()) return ""
        val output = StringBuilder((value.size + 2) / 3 * 4)
        var offset = 0
        while (offset < value.size) {
            val remaining = value.size - offset
            val first = value[offset].toInt() and 0xff
            val second = if (remaining > 1) value[offset + 1].toInt() and 0xff else 0
            val third = if (remaining > 2) value[offset + 2].toInt() and 0xff else 0
            val bits = (first shl 16) or (second shl 8) or third
            output.append(ALPHABET[(bits ushr 18) and 63])
            output.append(ALPHABET[(bits ushr 12) and 63])
            output.append(if (remaining > 1) ALPHABET[(bits ushr 6) and 63] else '=')
            output.append(if (remaining > 2) ALPHABET[bits and 63] else '=')
            offset += 3
        }
        return output.toString()
    }

    fun decode(value: String): ByteArray? {
        if (value.isEmpty() || value.length % 4 != 0 || value.any { it.code > 127 }) return null
        val padding = value.takeLastWhile { it == '=' }.length
        if (padding > 2 || value.dropLast(padding).contains('=')) return null
        val output = ByteArray(value.length / 4 * 3 - padding)
        var written = 0
        for (offset in value.indices step 4) {
            var bits = 0
            for (index in 0..3) {
                val char = value[offset + index]
                val digit = when (char) {
                    in 'A'..'Z' -> char.code - 'A'.code
                    in 'a'..'z' -> char.code - 'a'.code + 26
                    in '0'..'9' -> char.code - '0'.code + 52
                    '+' -> 62
                    '/' -> 63
                    '=' -> 0
                    else -> return null
                }
                bits = (bits shl 6) or digit
            }
            for (shift in intArrayOf(16, 8, 0)) {
                if (written < output.size) output[written++] = (bits ushr shift).toByte()
            }
        }
        if (encode(output) != value) return null
        return output
    }
}
