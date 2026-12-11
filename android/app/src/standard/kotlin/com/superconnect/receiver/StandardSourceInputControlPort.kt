package com.superconnect.receiver

import com.superconnect.protocol.InputCodec
import com.superconnect.protocol.InputEvent

/** Native INPUT/Reset adapter; capability and OS consent remain owned by the caller. */
internal class StandardSourceInputControlPort(
    private val input: (InputEvent) -> Boolean = { false },
    private val resetEffect: (String) -> Unit = {},
) {
    fun consume(
        capability: StandardSourceCapabilityDriver?,
        source: ByteArray,
        fail: (String, StandardSourceSessionFailure) -> Unit,
    ): Boolean {
        val policy = capability?.resolvedIntent()?.inputPolicy
        if (policy != IntentV2InputPolicy.RemoteControl &&
            policy != IntentV2InputPolicy.RequestControl) return false
        val event = InputCodec.decode(source) ?: run {
            fail("malformed source INPUT", StandardSourceSessionFailure.ProtocolIncompatible)
            return false
        }
        return runCatching { input(event) }.getOrDefault(false)
    }

    fun reset(reason: String) = resetEffect(reason)
}
