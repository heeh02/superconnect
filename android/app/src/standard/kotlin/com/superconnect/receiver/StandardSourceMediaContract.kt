package com.superconnect.receiver

/** Value-only source media wire contract. No protocol or capability version is used as a fallback. */
internal object StandardSourceMediaContract {
    const val VERSION_FIELD = "frameMetaVersion"
    const val REQUIRED_VERSION = 2

    fun exactVersion(value: Any?): Int? {
        val number = value as? Number ?: return null
        val long = number.toLong()
        if (number.toDouble() != long.toDouble() || long !in 0..Int.MAX_VALUE.toLong()) return null
        return long.toInt()
    }
}
