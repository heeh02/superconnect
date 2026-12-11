package com.superconnect.receiver

import com.superconnect.protocol.Frame

/** Releases a decoded payload unless the route explicitly transferred that exact array. */
internal fun consumeSessionFrame(
    frame: Frame,
    route: (channel: Int, flags: Int, payload: ByteArray) -> Boolean,
): Boolean {
    var transferred = false
    try {
        transferred = route(frame.channel, frame.flags, frame.payload)
    } finally {
        if (!transferred) frame.payload.fill(0)
    }
    return transferred
}

/**
 * Releases a complete decoder batch if routing a current frame throws. Payloads explicitly
 * transferred by earlier successful routes remain owned by their consumers; current and unvisited
 * payloads are overwritten before the exception escapes.
 */
internal fun consumeSessionFrames(
    frames: List<Frame>,
    route: (channel: Int, flags: Int, payload: ByteArray) -> Boolean,
) {
    // Allocate all bookkeeping before invoking a consumer; after a true return, recording the
    // transfer is a non-allocating Boolean store and cannot itself expose the transferred bytes.
    val transferred = BooleanArray(frames.size)
    try {
        frames.forEachIndexed { index, frame ->
            transferred[index] = consumeSessionFrame(frame, route)
        }
    } finally {
        frames.forEachIndexed { index, frame ->
            if (!transferred[index]) frame.payload.fill(0)
        }
    }
}
