package com.superconnect.receiver

/** Exact retryable owner for ConnectivityManager callback registrations. */
internal class StandardSourceCallbackRegistrations<T : Any>(
    private val unregister: (T) -> Unit,
) : AutoCloseable {
    private val lock = Any()
    private val values = java.util.IdentityHashMap<T, Boolean>()

    fun registered(value: T) = synchronized(lock) { values[value] = true }

    fun closeAndReport(): Boolean {
        val snapshot = synchronized(lock) { values.keys.toList() }
        for (value in snapshot) {
            if (runCatching { unregister(value) }.isFailure) return false
            synchronized(lock) { values.remove(value) }
        }
        return synchronized(lock) { values.isEmpty() }
    }

    override fun close() { check(closeAndReport()) { "network callbacks did not unregister" } }
}

internal class StandardSourcePathMonitorRegistrationException(
    val rollbackDrained: Boolean,
    cause: Throwable,
) : IllegalStateException("source path callback registration failed", cause)

internal fun <T : Any> standardSourceRegisterPlatformCallbacks(
    registrations: StandardSourceCallbackRegistrations<T>,
    preferred: T,
    default: T,
    registerPreferred: (T) -> Unit,
    registerDefault: (T) -> Unit,
) {
    try {
        registerPreferred(preferred)
        registrations.registered(preferred)
        registerDefault(default)
        registrations.registered(default)
    } catch (error: Throwable) {
        throw StandardSourcePathMonitorRegistrationException(
            registrations.closeAndReport(), error,
        )
    }
}
