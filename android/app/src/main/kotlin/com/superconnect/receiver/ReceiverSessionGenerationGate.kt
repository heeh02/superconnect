package com.superconnect.receiver

/** Prevents a queued teardown from mutating a newer authorized Receiver session. */
internal class ReceiverSessionGenerationGate {
    private val lock = Any()
    private var activeGeneration = 0L

    fun begin(generation: Long, stopPrevious: () -> Unit = {}): Boolean = synchronized(lock) {
        if (generation <= 0L) return@synchronized false
        if (activeGeneration != 0L && activeGeneration != generation) stopPrevious()
        activeGeneration = generation
        true
    }

    fun endIfCurrent(generation: Long): Boolean = synchronized(lock) {
        if (generation <= 0L || activeGeneration != generation) return@synchronized false
        activeGeneration = 0L
        true
    }

    fun currentGeneration(): Long = synchronized(lock) { activeGeneration }

    fun clear() = synchronized(lock) { activeGeneration = 0L }
}
