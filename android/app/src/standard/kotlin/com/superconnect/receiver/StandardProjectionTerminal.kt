package com.superconnect.receiver

/** Pure one-shot terminal selector: failure outranks a later cleanup stop. */
internal class StandardProjectionTerminal {
    private var value: StandardProjectionStatus? = null

    @Synchronized fun stop(detail: String) {
        if (value == null) value = StandardProjectionStatus(StandardProjectionPhase.Stopped, detail)
    }

    @Synchronized fun fail(detail: String) {
        if (value == null) value = StandardProjectionStatus(StandardProjectionPhase.Failed, detail)
    }

    @Synchronized fun take(): StandardProjectionStatus =
        value ?: StandardProjectionStatus(StandardProjectionPhase.Stopped)
}

internal fun StandardSourceConnectionTerminal.toProjectionTerminalPhase(): StandardProjectionPhase =
    if (this == StandardSourceConnectionTerminal.UserCancelled) StandardProjectionPhase.Stopped
    else StandardProjectionPhase.Failed

internal fun StandardSourceRecoverySnapshot.toProjectionTerminalDecision():
    Pair<StandardProjectionPhase, String> {
    val projected = terminalReason?.toProjectionTerminalPhase() ?: StandardProjectionPhase.Failed
    val fallback = if (projected == StandardProjectionPhase.Stopped) "source stopped"
        else "source recovery terminal"
    return projected to (detail ?: fallback)
}
