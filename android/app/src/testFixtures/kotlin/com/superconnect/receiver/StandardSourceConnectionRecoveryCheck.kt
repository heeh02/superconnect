package com.superconnect.receiver

private fun effect(
    effects: List<StandardSourceConnectionRecoveryEffect>,
    predicate: (StandardSourceConnectionRecoveryEffect) -> Boolean,
): StandardSourceConnectionRecoveryEffect = effects.single(predicate)

fun main() {
    StandardSourceConnectionRecoveryRuntime(firstRequestId = 41).use { runtime ->
        val start = runtime.start()
        val firstDiscovery = (effect(start) {
            it is StandardSourceConnectionRecoveryEffect.RefreshDiscovery
        } as StandardSourceConnectionRecoveryEffect.RefreshDiscovery).generation
        val recoveryTimer = (effect(start) {
            it is StandardSourceConnectionRecoveryEffect.ArmTimer && it.recoveryWindow
        } as StandardSourceConnectionRecoveryEffect.ArmTimer).token

        val path = runtime.pathChanged(1, available = true, defaultRouteReady = true)
        val discovery = (effect(path) {
            it is StandardSourceConnectionRecoveryEffect.RefreshDiscovery
        } as StandardSourceConnectionRecoveryEffect.RefreshDiscovery).generation
        check(discovery != firstDiscovery)
        val dial = runtime.endpointObserved(discovery, 7)
        val attempt = (effect(dial) {
            it is StandardSourceConnectionRecoveryEffect.Dial
        } as StandardSourceConnectionRecoveryEffect.Dial).attempt
        check(runtime.dialSucceeded(attempt - 1).isEmpty()) { "stale attempt mutated Rust owner" }
        val connected = runtime.dialSucceeded(attempt)
        val session = (effect(connected) {
            it is StandardSourceConnectionRecoveryEffect.Connected
        } as StandardSourceConnectionRecoveryEffect.Connected).session

        val lost = runtime.connectionLost(session, StandardSourceConnectionFailure.NetworkDown)
        check(lost.any { it == StandardSourceConnectionRecoveryEffect.CloseSession(session) })
        check(lost.any { it is StandardSourceConnectionRecoveryEffect.Recovering })
        check(runtime.connectionLost(session, StandardSourceConnectionFailure.NetworkDown).isEmpty()) {
            "stale session callback was not fenced"
        }
        check(runtime.timerFired(recoveryTimer).isEmpty()) { "cancelled timer was not fenced" }
        val retryDiscovery = (effect(lost) {
            it is StandardSourceConnectionRecoveryEffect.RefreshDiscovery
        } as StandardSourceConnectionRecoveryEffect.RefreshDiscovery).generation
        val retryDial = runtime.endpointObserved(retryDiscovery, 8)
        val retryAttempt = (effect(retryDial) {
            it is StandardSourceConnectionRecoveryEffect.Dial
        } as StandardSourceConnectionRecoveryEffect.Dial).attempt
        check(runtime.dialSucceeded(attempt).isEmpty()) { "old dial result crossed recovery" }
        val reconnected = runtime.dialSucceeded(retryAttempt)
        val nextSession = (effect(reconnected) {
            it is StandardSourceConnectionRecoveryEffect.Connected
        } as StandardSourceConnectionRecoveryEffect.Connected).session
        check(nextSession != session)

        val terminal = runtime.connectionLost(
            nextSession,
            StandardSourceConnectionFailure.AuthenticationRejected,
        )
        check(terminal.any { it == StandardSourceConnectionRecoveryEffect.CloseSession(nextSession) })
        check(terminal.any {
            it == StandardSourceConnectionRecoveryEffect.Terminal(
                StandardSourceConnectionTerminal.AuthenticationRejected,
            )
        })
        check(runtime.pathChanged(2, available = true, defaultRouteReady = true).isEmpty())
    }
    nativeFreeFailuresRetainExactHandlesForRetry()
    println("ok: Android STANDARD executes Rust connection recovery and fences stale callbacks")
}

private fun nativeFreeFailuresRetainExactHandlesForRetry() {
    var recoveryFrees = 0
    val runtime = StandardSourceConnectionRecoveryRuntime(501) { handle ->
        recoveryFrees += 1
        if (recoveryFrees == 1) error("synthetic recovery free failure")
        StandardSourceConnectionRecoveryNative.nativeFree(handle)
    }
    check(runCatching(runtime::close).isFailure && runCatching(runtime::snapshot).isSuccess) {
        "connection recovery handle was cleared before native free succeeded"
    }
    runtime.close()
    check(recoveryFrees == 2 && runCatching(runtime::snapshot).isFailure)

    var ledgerFrees = 0
    val ledger = StandardSourceMediaLedger(701, 1) { handle ->
        ledgerFrees += 1
        if (ledgerFrees == 1) error("synthetic ledger free failure")
        StandardSourceMediaLedgerNative.nativeFree(handle)
    }
    check(runCatching(ledger::close).isFailure && ledger.snapshot().pending == 0L) {
        "media ledger handle was cleared before native free succeeded"
    }
    check(runCatching { ledger.record(1, 1, 1) }.isFailure) {
        "finalized ledger accepted new work while native free retry remained"
    }
    ledger.close()
    check(ledgerFrees == 2 && ledger.snapshot().pending == 0L)
}
