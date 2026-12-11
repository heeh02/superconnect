package com.superconnect.receiver

import java.util.concurrent.atomic.AtomicLong

internal object StandardSourceStreamEpoch {
    private val next = AtomicLong((System.nanoTime() and Long.MAX_VALUE).coerceAtLeast(1))
    fun take(): Long = next.getAndUpdate {
        check(it < Long.MAX_VALUE - 1) { "Standard source stream epoch exhausted" }
        it + 2
    }
}
