package com.superconnect.receiver

/** Serialized by the Activity lifecycle lock. Session ownership outlives a Surface. Even two
 * identical configurations for one owner are distinct notifications and must not race the UI. */
internal class ReceiverVideoConfiguration<T : Any> {
    class Ticket<T>(val owner: T, val width: Int, val height: Int, val codec: String, val lowLatency: Boolean)
    private var latest: Ticket<T>? = null

    fun replace(owner: T, width: Int, height: Int, codec: String, lowLatency: Boolean): Ticket<T> =
        Ticket(owner, width, height, codec, lowLatency).also { latest = it }

    fun current(owner: T?): Ticket<T>? = latest?.takeIf { it.owner === owner }

    fun clear() { latest = null }
}
