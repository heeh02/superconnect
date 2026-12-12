package com.superconnect.receiver

private fun activate(
    generation: Long,
    resets: MutableList<String>,
    states: MutableList<InputOwnershipState>,
    resetAvailable: Boolean = true,
): InputOwnershipRuntime = InputOwnershipRuntime(
    sendRemoteReset = { owner, reason -> check(owner == generation); resets += reason; resetAvailable },
    onStateChanged = { _, state -> states += state },
).also {
    it.begin(generation)
    check(it.snapshot() == InputOwnershipSnapshot(InputOwnershipState.Remote, generation))
}

private fun escapeIsLocalOnly() {
    val resets = mutableListOf<String>()
    val states = mutableListOf<InputOwnershipState>()
    activate(7, resets, states).use { ownership ->
        check(!ownership.routeInput(InputOwnershipKind.Key, 6))
        check(ownership.owns(7) && !ownership.owns(6))
        check(ownership.routeInput(InputOwnershipKind.Key, 7))
        ownership.escapeGesture("right_alt")
        check(ownership.snapshot() == InputOwnershipSnapshot(InputOwnershipState.Local, 0))
        check(!ownership.routeInput(InputOwnershipKind.Key))
        check(resets == listOf("right_alt"))
        check(states == listOf(
            InputOwnershipState.Arming,
            InputOwnershipState.Remote,
            InputOwnershipState.Releasing,
            InputOwnershipState.Local,
        ))
    }
}

private fun disconnectAndStaleGenerationAreBounded() {
    val resets = mutableListOf<String>()
    val states = mutableListOf<InputOwnershipState>()
    activate(11, resets, states, resetAvailable = false).use { ownership ->
        ownership.connectionLost(10)
        check(ownership.snapshot().state == InputOwnershipState.Remote)
        ownership.connectionLost(11)
        check(ownership.snapshot() == InputOwnershipSnapshot(InputOwnershipState.Local, 0))
        check(resets == listOf("disconnect"))
        ownership.connectionLost(11)
        check(resets.size == 1)
    }
}

private fun generationsAndSequencesStaySingleOwner() {
    val resets = mutableListOf<String>()
    val states = mutableListOf<InputOwnershipState>()
    activate(20, resets, states).use { ownership ->
        repeat(64) { check(ownership.routeInput(InputOwnershipKind.Pointer)) }
        ownership.releaseRequested("test_release")
        check(ownership.snapshot().state == InputOwnershipState.Local)
        ownership.begin(20)
        check(ownership.snapshot().state == InputOwnershipState.Local) {
            "a released generation cannot be armed twice"
        }
        ownership.begin(21)
        check(ownership.snapshot() == InputOwnershipSnapshot(InputOwnershipState.Remote, 21))
    }
}

fun main() {
    check(InputOwnershipNative.nativeAbiVersion() == 1)
    val reset = InputOwnershipNative.nativeEncodeInputReset("fullscreen_exit")!!
    check(String(reset) == "{\"type\":\"input_reset\",\"reason\":\"fullscreen_exit\"}")
    check(InputOwnershipNative.nativeDecodeInputReset(reset) == "fullscreen_exit")
    check(InputOwnershipNative.nativeEncodeInputReset("bad-reason") == null)
    check(InputOwnershipNative.nativeDecodeInputReset("{}".toByteArray()) == null)
    val ping = SessionControlNative.nativeEncode(
        SessionControlNative.KIND_PING, SessionControlNative.FIELD_T0, 7, 123456789, 0, 0,
    )!!
    check(String(ping) == "{\"type\":\"ping\",\"seq\":7,\"t0\":123456789}")
    check(SessionControlNative.nativeDecode(ping)!!.contentEquals(longArrayOf(
        SessionControlNative.KIND_PING.toLong(), SessionControlNative.FIELD_T0.toLong(),
        7, 123456789, 0, 0,
    )))
    check(SessionControlNative.nativeEncode(SessionControlNative.KIND_PING, 0, 0, 0, 0, 0) == null)
    check(SessionControlNative.nativeDecode("{}".toByteArray()) == null)
    escapeIsLocalOnly()
    disconnectAndStaleGenerationAreBounded()
    generationsAndSequencesStaySingleOwner()
    println("Android active Rust input ownership: escape/disconnect/generation/sequence vectors passed")
}
